//! Implementation for HTMLImageElement interface
//!
//! Production-quality image loading per HTML Standard §4.8.3 "The img element"
//!
//! ## Event Timing Per Spec
//!
//! When `src` is set, the spec requires:
//! 1. **Queue a microtask** to start the "update the image data" algorithm
//!    - This allows `img.onload = fn` to be set after `img.src = url`
//! 2. **Fire events via task queue** (macrotask, not synchronously)
//!    - Events must not fire during script execution that set src
//!
//! ## Cancellation
//!
//! Each `set_src` call increments a generation counter. If src is changed
//! again before the load completes, the old load is cancelled and its
//! events are not fired.
//!
//! ## Image requests and decoding
//!
//! The element has a current request and a pending request (HTML 4.8.4.3),
//! each with a state, a current URL and image data. A response's body is
//! typed by MIME Sniffing's rules for images and decoded through the
//! platform (`platform.decodeImage`, behind the `image_decoding`
//! capability); the decoded RGBA8 is the request's image data, which
//! naturalWidth, naturalHeight, complete, decode() and the 2D context's
//! drawImage read (the last through dom.image_sources).
//!
//! An image whose dimensions the platform obtained is an image, even when
//! the rest of its data ended early or was corrupt: the platform returns it
//! partial (platform.ImageDecodeStatus), and - as in every browser - the
//! request becomes completely available, load fires, and its decoded part
//! is drawn. Only an image whose dimensions cannot be obtained is broken
//! (HTML "update the image data": "corrupted in some fatal way such that the
//! image dimensions cannot be obtained").
//!
//! Spec: https://html.spec.whatwg.org/multipage/images.html#update-the-image-data

const std = @import("std");
const invariant = @import("invariant");
const log = std.log.scoped(.img);
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const fetch = @import("fetch");
const HTMLImageElement = interfaces.HTMLImageElement;
const Element = interfaces.Element;
const EventTarget = interfaces.EventTarget;
const Event = interfaces.Event;
const same_object = @import("dom").same_object;
const platform = @import("platform");
const dom = @import("dom");
const reflection = @import("dom").reflection;
const available_images = dom.style.engine.available_images;
const image_decodes = dom.image_decodes;

// Event loop for microtask/task queuing
const event_loop_mod = @import("streams_event_loop");

pub const State = HTMLImageElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// HTML 4.8.4.3: an image request's state.
pub const RequestState = enum { unavailable, partially_available, completely_available, broken };

/// An image request's image data, decoded: RGBA8, straight alpha, rows top
/// down, OWNED by the element's allocator.
const DecodedImage = *available_images.Image;

/// HTML 4.8.4.3 "image request": its state, current URL and image data.
const ImageRequest = struct {
    state: RequestState = .unavailable,
    /// The current URL, OWNED; empty is the empty string.
    url: []u8 = &.{},
    image: ?DecodedImage = null,
    /// The update of the image data this request belongs to
    /// (InternalState.load_generation when it was made).
    generation: u64 = 0,
    /// HTML 4.8.4.3: the selected source's current pixel density.
    pixel_density: f64 = 1,
    /// The width of the image that this goes by, where its `sizes` is `auto` (`widthMoved`).
    auto_width: ?f64 = null,
    /// The CORS setting and origin at source selection, retained until the
    /// request ends. Attribute changes cannot retag a completed image.
    cors: available_images.CorsSetting = .none,
    origin: ?*dom.origin_record.OriginRecord = null,
    /// Broken because the element has no source, not because an image could not be had (`imageUsability`).
    sourceless: bool = false,

    fn available(self: *const ImageRequest) bool {
        return self.state == .partially_available or self.state == .completely_available;
    }

    /// "Forget image request's image data": the image goes, the state and
    /// URL stay.
    fn forgetImage(self: *ImageRequest, allocator: std.mem.Allocator) void {
        _ = allocator;
        if (self.image) |image| image.release();
        self.image = null;
    }

    fn setUrl(self: *ImageRequest, allocator: std.mem.Allocator, url: []const u8) void {
        const copy = allocator.dupe(u8, url) catch return;
        allocator.free(self.url);
        self.url = copy;
    }

    fn deinit(self: *ImageRequest, allocator: std.mem.Allocator) void {
        self.forgetImage(allocator);
        allocator.free(self.url);
        if (self.origin) |origin| origin.release();
        self.* = .{};
    }
};

/// A decode() promise waiting for its element's current request.
const PendingDecode = struct {
    capability: engine.PromiseCapability,
    /// The current request it waits on (ImageRequest.generation).
    generation: u64,
};

/// Internal state for HTMLImageElement implementation
///
/// Contains private data for async image loading:
/// - load_generation: Counter for cancellation (newer loads cancel older ones)
/// - current / pending: the image requests (HTML 4.8.4.3)
/// - complete: Whether the update in flight has settled
pub const InternalState = struct {
    /// Its insertion, removing and moving steps for a picture parent, this
    /// kind's own (dom.node_steps; lane ins653, [ruling ins653-8]); a source
    /// element's are HTMLSourceElement's.
    pub const node_steps: dom.node_steps.Steps = .{
        .insertion = &imgInsertionSteps,
        .removing = &imgRemovingSteps,
        .moving = &imgMovingSteps,
        .adopting = &adoptingSteps,
        .attribute_changed = .of(Stepped, attributeChangeSteps),
    };
    /// An img that was never given a source is its attributes: nothing was asked of its requests (dom.plain_teardown,
    /// dom.prepared_elements). `getOrCreateInternal` makes the state.
    pub const plain_teardown: dom.plain_teardown.Level = .{ .counted_when_made = &pictureBytes };

    /// Generation counter for load cancellation
    /// Each set_src call increments this; older loads check and abort if superseded
    load_generation: u64 = 0,

    /// Whether the update of the image data in flight has settled - its
    /// fetch done and its event fired or dropped. (The `complete` IDL
    /// attribute reads the requests, not this.)
    complete: bool = true,

    /// HTML 4.8.4.3: the current request, and the pending request.
    current: ImageRequest = .{},
    pending: ?ImageRequest = null,
    /// The element's source names another image than the current request's, and no request for that one is made yet: from the
    /// mutation until the update's microtask (`sourceMoved`).
    source_moved: bool = false,
    /// decode() promises waiting for the current request to settle.
    decodes: std.ArrayList(PendingDecode) = .empty,

    /// The allocator used for this internal state
    allocator: std.mem.Allocator = undefined,
    document: ?same_object.Link = null,
    /// HTML 4.8.4.3: the element's *dimension attribute source*, where that is a source element of its picture (`dimensionSourceMoved`).
    /// It is not held: a source that goes is a relevant mutation, which chooses again.
    dimension_source: ?same_object.Link = null,
    document_abort_pending: ?u64 = null,
    active_fetch: ?*ImageFetch = null,
    event_pending: bool = false,
    /// The element's one pending-activity keep for "update the image data"
    /// is held: a restarted update keeps no second one (the keep is
    /// counted), and only the first release of it ends it.
    kept_alive: bool = false,
    /// The update's counted reference on the element, taken and ended with
    /// the keep: refcount step 5d's GCReachableRef in shadow mode - the keep
    /// (the old net, until step 9) plus this. WebKit's ImageLoader holds
    /// `RefPtr<Element> m_protectedElement` while an event is pending
    /// (Source/WebCore/loader/ImageLoader.h).
    load_ref: dom.node_holds.CountedRef = .{},
    /// The element's slab generation when the keep was taken: `releaseLoad`
    /// releases the keep and the counted reference only while the slot is
    /// still that element's (as `releaseLoadHold` checks before it calls).
    /// A walk of the registry - keyed by address - can reach a state whose
    /// slot went without the element's deinit; releasing through that slot
    /// read a freed Instance (lane hard1: the heap zeroes a freed slot's
    /// Instance words, tests/html/image_fetch_detach_test.zig).
    kept_generation: u64 = 0,
    /// The document whose load event the element's update of the image data
    /// delays, with its slab generation (HTML "update the image data" step
    /// 26: an eager img's fetch "must delay the load event of element's node
    /// document until the task that is queued by the networking task source
    /// once the resource has been fetched has been run"). One per element:
    /// an update that supersedes another keeps it. Ended with the update's
    /// keep (`releaseLoad`: its event's task ran or was dropped, a document
    /// abort, its realm's end, a document that will never be fully active)
    /// and by `deinit`.
    load_delay: ?same_object.Link = null,
    /// The decode img.decode() asked the Browser's image decode thread for
    /// (dom.image_decodes), for the current request: the asker's reference
    /// on the job, given back - and the job canceled - when its answer has
    /// run or can no longer matter (`endDecodeJob`) [ruling imgdecode1-1].
    decode_job: ?*image_decodes.Job = null,
    /// While a decode() waits on that job, the element is kept for it, as
    /// the update's keep holds it while it loads (`keepLoad`): a pending
    /// promise must still settle when script holds it and not the img. The
    /// keep, its counted reference and its slab generation, as the update's.
    decode_kept: bool = false,
    decode_kept_generation: u64 = 0,
    decode_ref: dom.node_holds.CountedRef = .{},
    /// HTML 2.5.7: the img's lazy load resumption steps, initially null -
    /// "the rest of [update the image data] starting with the step labeled
    /// fetch the image" (step 28.1): the deferred update's URL, its
    /// generation and where its script was (`LazyFetch`).
    lazy_fetch: ?LazyFetch = null,
    /// HTML 4.8.4.3: the *last auto-sizes width*, in CSS px.
    auto_width: ?f64 = null,
    /// The update that no mutation began but another environment (`loadForEnvironment`).
    environment_generation: u64 = 0,

    fn keepLoad(self: *InternalState, instance: *runtime.Instance) void {
        if (self.kept_alive) return;
        // A keep the engine could not record is not taken (lane traceerr1):
        // `kept_alive` stays false, and the next load tries again.
        engine.keepPlatformObjectAliveChecked(instance) catch return;
        self.kept_alive = true;
        self.kept_generation = runtime.SlabAllocator.generationOf(instance);
        self.load_ref.take(instance, dom.instance_bridge.getNodeBase(instance));
    }

    fn releaseLoad(self: *InternalState, instance: *runtime.Instance) void {
        // The update has ended: so has its delay of the load event.
        self.endLoadDelay();
        if (!self.kept_alive) return;
        self.kept_alive = false;
        // The slot is no longer the element the keep was taken for: what
        // the keep held went with the slot, and nothing of it is read.
        if (runtime.SlabAllocator.generationOf(instance) != self.kept_generation) {
            self.load_ref = .{};
            return;
        }
        engine.releasePlatformObject(instance);
        self.load_ref.release(instance);
    }

    /// Keep the element while a decode() waits on the decode thread's job.
    fn keepDecode(self: *InternalState, instance: *runtime.Instance) void {
        if (self.decode_kept) return;
        // A keep the engine could not record is not taken (lane traceerr1):
        // the decode still runs, and its answer checks the element's slot.
        engine.keepPlatformObjectAliveChecked(instance) catch return;
        self.decode_kept = true;
        self.decode_kept_generation = runtime.SlabAllocator.generationOf(instance);
        self.decode_ref.take(instance, dom.instance_bridge.getNodeBase(instance));
    }

    /// The decode's job ends - answered, or moot: canceled, so the thread
    /// skips it if it has not run it, and its answer finds nothing to do;
    /// the asker's reference goes, and the keep with it - here, on the
    /// element's own thread, never in a task's drop (lesson
    /// architecture-a-hold-on-pending-work-ends-when-the-work-becomes-moot).
    /// `instance` null: the element itself is going (`deinit`), and what
    /// the keep held went with it.
    fn endDecodeJob(self: *InternalState, instance: ?*runtime.Instance) void {
        if (self.decode_job) |job| {
            self.decode_job = null;
            job.cancel();
            job.release();
        }
        if (!self.decode_kept) return;
        self.decode_kept = false;
        const element = instance orelse {
            self.decode_ref = .{};
            return;
        };
        if (runtime.SlabAllocator.generationOf(element) != self.decode_kept_generation) {
            self.decode_ref = .{};
            return;
        }
        engine.releasePlatformObject(element);
        self.decode_ref.release(element);
    }

    /// Delay `document`'s load event for this element's update ("delay the
    /// load event", Blink's IncrementLoadEventDelayCount in ImageLoader). A
    /// delay held on another document - the element was adopted - ends.
    fn delayLoad(self: *InternalState, document: *runtime.Instance) void {
        if (self.load_delay) |held| {
            if (held.instance == document and held.isLive()) return;
            self.endLoadDelay();
        }
        self.load_delay = same_object.Link.to(document);
        dom.document_lifecycle.delayLoadEvent(document);
    }

    /// The end of the element's delay, if it holds one; a document that has
    /// gone is not undelayed. Undelaying only queues the load event's task
    /// (Document's loadDelayMayHaveEnded), so it is safe from any caller.
    fn endLoadDelay(self: *InternalState) void {
        const held = self.load_delay orelse return;
        self.load_delay = null;
        if (dom.document_lifecycle.load_delay_traced) dom.document_lifecycle.load_delay_log.debug("{d} ms img {x} ends its delay of doc {x}", .{ dom.document_lifecycle.loadDelayTraceMs(), @intFromPtr(self), @intFromPtr(held.instance) });
        if (held.isLive()) dom.document_lifecycle.undelayLoadEvent(held.instance);
    }

    /// Set the img's lazy load resumption steps to null.
    fn clearLazyFetch(self: *InternalState) void {
        const lazy = self.lazy_fetch orelse return;
        self.lazy_fetch = null;
        lazy.deinit();
    }

    fn cancelFetch(self: *InternalState) void {
        self.document_abort_pending = null;
        if (self.active_fetch) |active| {
            self.active_fetch = null;
            if (active.fetch) |transport| transport.terminate();
            active.allocator.destroy(active);
        }
    }

    /// Whether there is no image, and no update of the image data that could bring one: no fetch, none that waits for a lazy
    /// load, and no source that changed with the update still to run.
    fn hasNoneComing(self: *const InternalState) bool {
        return self.current.state == .unavailable and self.pending == null and self.complete and !self.source_moved and self.lazy_fetch == null;
    }

    /// Whether the current request's image is the one the element's source names, as far as is known (`sourceMoved`).
    fn showsItsSource(self: *const InternalState) bool {
        if (self.source_moved) return false;
        const pending = self.pending orelse return true;
        // (One that the environment asked for takes its place when it is there, and not before: 4.8.4.3.13.)
        return self.environment_generation == self.load_generation or std.mem.eql(u8, pending.url, self.current.url);
    }

    /// "Abort the image request" for the pending request and set it to
    /// null.
    fn abortPending(self: *InternalState) void {
        if (self.pending) |*pending| pending.deinit(self.allocator);
        self.pending = null;
    }

    /// The element's requests and decode() promises go with it (or with its
    /// realm): nothing is settled, the capabilities are released.
    fn forgetRequests(self: *InternalState, instance: ?*runtime.Instance) void {
        self.endDecodeJob(instance);
        self.abortPending();
        self.current.deinit(self.allocator);
        self.forgetDecodes();
    }

    fn forgetDecodes(self: *InternalState) void {
        for (self.decodes.items) |*decode| engine.releasePromiseCapability(&decode.capability);
        self.decodes.deinit(self.allocator);
        self.decodes = .empty;
    }

    pub fn deinit(self: *InternalState) void {
        self.endLoadDelay();
        self.cancelFetch();
        self.clearLazyFetch();
        self.forgetRequests(null);
        // The element is going: a reference its update still held went with
        // it (forgotten, never released).
        self.load_ref = .{};
    }
};

/// What "update the image data" found before its microtask: a URL to fetch,
/// no selected source (step 11), or a selected source that does not parse
/// (step 13).
const Selection = enum { fetch, no_source, bad_url, select_source };

/// Context for microtask callback that initiates image loading
/// This is allocated on the heap and freed after the microtask executes
const LoadMicrotaskContext = struct {
    instance: *runtime.Instance,
    realm: runtime.Context,
    instance_generation: u64,
    generation: u64,
    selection: Selection,
    /// The URL to fetch; for `bad_url`, the selected source; empty for
    /// `no_source`.
    url: []const u8,
    allocator: std.mem.Allocator,
    /// Where the script that queued this microtask was (`queuingLocation`),
    /// for the CSP violations of the request it makes; OWNED.
    location: ?engine.ScriptLocation = null,

    pub fn deinit(self: *LoadMicrotaskContext) void {
        if (self.location) |location| location.deinit(self.allocator);
        self.allocator.free(self.url);
        self.allocator.destroy(self);
    }
};

/// The img's lazy load resumption steps (HTML 2.5.7; "update the image
/// data" step 28.1): fetch `url` for the update `generation`, with the CSP
/// violation location the update's script left (`queuingLocation`). OWNED,
/// in the element's context allocator.
const LazyFetch = struct {
    url: []const u8,
    generation: u64,
    location: ?engine.ScriptLocation,
    allocator: std.mem.Allocator,

    fn deinit(self: LazyFetch) void {
        if (self.location) |location| location.deinit(self.allocator);
        self.allocator.free(self.url);
    }
};

/// Event type enum for image loading
const ImageEventType = enum { load, @"error" };

/// What the task that ends an update applies to the element's requests
/// before its event.
const Outcome = union(enum) {
    /// The request of this update decoded: it becomes the current request,
    /// completely available, with this image (OWNED until applied).
    loaded: DecodedImage,
    /// The request of this update is broken: "the image data is not in a
    /// supported file format" (or no response arrived).
    broken,
    /// Steps 11 and 13: no request was made; the current URL becomes `url`
    /// (OWNED) and error fires only when the element has a src attribute
    /// (`only_with_src`) - step 11 - or always - step 13.
    no_request: struct { url: []u8, only_with_src: bool },
    /// Step 7: the image data is already current; only the current URL and
    /// load event wait for this task. Owns the URL until applied/dropped.
    cached: []const u8,

    fn deinit(self: *Outcome, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .loaded => |image| image.release(),
            .no_request => |n| allocator.free(n.url),
            .cached => |url| allocator.free(url),
            .broken => {},
        }
        self.* = .broken;
    }

    fn eventType(self: Outcome) ImageEventType {
        return if (self == .loaded or self == .cached) .load else .@"error";
    }
};

/// Context for task callback that fires load/error event
/// This is allocated on the heap and freed after the task executes
const FireEventTaskContext = struct {
    instance: *runtime.Instance,
    instance_generation: u64,
    generation: u64,
    outcome: Outcome,
    /// Whether the event fires, and which (set when the outcome is applied).
    fire: bool = true,
    event_type: ImageEventType = .load,
    allocator: std.mem.Allocator,

    pub fn deinit(self: *FireEventTaskContext) void {
        self.outcome.deinit(self.allocator);
        self.allocator.destroy(self);
    }
};

// Use shared InstanceRegistry utility for internal state management
const utils = @import("webidl").utils;
const Registry = runtime.InstanceRegistry(.html_image_element, InternalState);

/// The state of `instance`, or null while nothing was asked of its requests: then it is what `InternalState`'s defaults say.
/// Read from the img's own State: an entry of the registry at its address may be a dead img's. Null for one that is gone too,
/// which a load's end may ask: a freed slot's words say nothing (runtime.OwnState `stateOf`).
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    if (runtime.SlabAllocator.generationOf(instance) == runtime.SlabAllocator.dead_generation) return null;
    return (instance.stateAs(State) orelse return null).own._internal;
}

fn getOrCreateInternal(instance: *runtime.Instance) !*InternalState {
    if (getInternal(instance)) |internal| return internal;
    // Registered, never looked up: an entry already at this address is a dead img's, and a new img
    // that took it for its own inherited the dead one's request state (or,
    // from an earlier runtime, a block that is gone). createIn frees and
    // reports a dead one's (docs/lessons/architecture-an-address-keyed-entry-a-teardown-misses-is-inherited.md).
    // The registry owns this block, so `Registry.remove` returns it to
    // the arena.
    const internal = try Registry.createIn(instance, runtime.arenaOf(instance));
    internal.* = .{ .allocator = instance.ctx.allocator };
    instance.getState(State).own._internal = internal;
    return internal;
}

/// HTMLImageElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.deinit();
    instance.getState(State).own._internal = null;
    Registry.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// Getter for crossOrigin: it reflects the crossorigin content attribute, a
/// nullable enumerated attribute limited to only known values (HTML 2.6.1,
/// 2.5.4): missing is null (No CORS), an invalid value is "anonymous".
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const value = attributeValue(instance, "crossorigin") orelse return null;
    if (std.ascii.eqlIgnoreCase(value, "use-credentials")) return runtime.DOMString.initInterned("use-credentials");
    return runtime.DOMString.initInterned("anonymous");
}

/// Setter for crossOrigin: null removes the content attribute, any other
/// value sets it.
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |v| {
        try Element.call_setAttribute(instance, runtime.DOMString.initInterned("crossorigin"), .{ .domstring = v });
    } else {
        try Element.call_removeAttribute(instance, runtime.DOMString.initInterned("crossorigin"));
    }
}

/// What of its Browser's figure goes with the element: its requests' pictures
/// that nothing else holds. In the collector's pause (dom.plain_teardown
/// `Level.counted_when_made`).
fn pictureBytes(instance: *const runtime.Instance) usize {
    const internal = Registry.get(instance) orelse return 0;
    var bytes: usize = 0;
    if (internal.current.image) |image| bytes += image.ofOneHolder();
    if (internal.pending) |pending| if (pending.image) |image| {
        bytes += image.ofOneHolder();
    };
    return bytes;
}

/// The current request's image, when the request is available (partially
/// or completely: HTML's "if the image is available").
fn availableImage(instance: *runtime.Instance) ?DecodedImage {
    const internal = getInternal(instance) orelse return null;
    if (!internal.current.available()) return null;
    return internal.current.image;
}

/// HTML "determine the dimensions" of an img (2.4, the dimension
/// attributes) with its density-corrected natural width and height when it
/// is available.
fn dimensions(instance: *runtime.Instance) struct { u32, u32 } {
    // 1. Being rendered: the content box's size - the layout capability's
    //    box (with none, nothing is rendered).
    if (renderedSize(instance)) |size| return size;
    // Steps 2-3. A raster image at density 1 with no EXIF resolution: its
    // natural size.
    var width: u32 = 0;
    var height: u32 = 0;
    if (availableImage(instance)) |image| {
        const natural = naturalSize(instance, image);
        width = asLong(natural.width);
        height = asLong(natural.height);
    }
    // Steps 4-5: the attributes, parsed as non-negative integers; an error
    // leaves the natural size.
    if (dimensionAttribute(instance, "width")) |value| width = value;
    if (dimensionAttribute(instance, "height")) |value| height = value;
    return .{ width, height };
}

/// Getter for width: "the width of this's dimensions".
pub fn get_width(instance: *runtime.Instance) anyerror!u32 {
    return dimensions(instance)[0];
}

/// Getter for height: "the height of this's dimensions".
pub fn get_height(instance: *runtime.Instance) anyerror!u32 {
    return dimensions(instance)[1];
}

/// Getter for naturalWidth: 0 unless the image is available, else its
/// density-corrected natural width.
/// Spec: https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-naturalwidth
pub fn get_naturalWidth(instance: *runtime.Instance) anyerror!u32 {
    const image = availableImage(instance) orelse return 0;
    return asLong(naturalSize(instance, image).width);
}

/// Getter for naturalHeight
/// Spec: https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-naturalheight
pub fn get_naturalHeight(instance: *runtime.Instance) anyerror!u32 {
    const image = availableImage(instance) orelse return 0;
    return asLong(naturalSize(instance, image).height);
}

/// HTML 4.8.4.3, "density-corrected natural width and height" of `image`, which `instance` has: over the density that its source was chosen
/// for, and as large in a layout (GitHub #1320). The default size of a drawing that gives none is no natural one: no density divides it
/// (Chrome 160 and Firefox 162).
fn naturalSize(instance: *runtime.Instance, image: DecodedImage) dom.image_sources.Picture {
    var picture: dom.image_sources.Picture = .of(image);
    const density = if (getInternal(instance)) |internal| internal.current.pixel_density else 1;
    if (density == 1 or image.sizeless) return picture;
    // HTML permits 0x (infinite natural dimensions) and a zero source size
    // (infinite density): the former is bound.
    const largest: f64 = @floatFromInt(std.math.maxInt(u32));
    for ([_]*f64{ &picture.width, &picture.height }) |side| {
        side.* /= density;
        side.* = if (std.math.isNan(side.*)) 0 else std.math.clamp(side.*, 0, largest);
    }
    return picture;
}

fn asLong(side: f64) u32 {
    return @intFromFloat(side);
}

/// Getter for complete
/// Spec: https://html.spec.whatwg.org/multipage/embedded-content.html#dom-img-complete
pub fn direct_complete(image: *const dom.NodeBase) bool {
    // 1. True if both src and srcset are omitted; if srcset is omitted and
    //    src is the empty string - the content attributes (the `src` IDL
    //    attribute resolves src="" to the document URL) ...
    const attributes = dom.element_data.ofElement(image);
    if (attributes.indexOfLocal("srcset") == null) {
        const src = attributes.valueAt(attributes.indexOfLocal("src") orelse return true).?;
        if (src.len == 0) return true;
    }
    // Nothing asked for its source's image yet.
    const internal = getInternal(image.instance()) orelse return false;
    // ... or if the current request is completely available or broken and
    // there is no pending request - nor one about to be made for another
    // image (`sourceMoved`).
    if (internal.pending != null or internal.source_moved) return false;
    return internal.current.state == .completely_available or internal.current.state == .broken;
}

/// currentSrc: the current request's current URL.
pub fn direct_currentSrc(image: *const dom.NodeBase) []const u8 {
    return if (getInternal(image.instance())) |internal| internal.current.url else "";
}

/// Getter for referrerPolicy
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "referrerpolicy",
        .keywords = reflection.referrer_policy_keywords,
    });
}

/// Getter for decoding
pub fn get_decoding(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "decoding",
        .keywords = &.{ "sync", "async", "auto" },
        .missing = "auto",
        .invalid = "auto",
    });
}

/// Getter for loading
pub fn get_loading(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "loading",
        .keywords = &.{ "eager", "lazy" },
        .missing = "eager",
        .invalid = "eager",
    });
}

/// Getter for fetchPriority
pub fn get_fetchPriority(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "fetchpriority",
        .keywords = &.{ "high", "low", "auto" },
        .missing = "auto",
        .invalid = "auto",
    });
}

/// Getter for x - CSSOM View 8: "the scaled x-coordinate of the left border
/// edge of the first box associated with the element, relative to the
/// initial containing block origin, ignoring any transforms that apply to the
/// element and its ancestors, or zero if there is no box." After the style
/// update a CSSOM View read makes, as Element's geometry reads do.
pub fn get_x(instance: *runtime.Instance) anyerror!i32 {
    dom.style.engine.updateStyleForRead(instance);
    const origin = boxOrigin(instance) orelse return 0;
    return origin.x;
}

/// Getter for y - as x, for the top border edge.
pub fn get_y(instance: *runtime.Instance) anyerror!i32 {
    dom.style.engine.updateStyleForRead(instance);
    const origin = boxOrigin(instance) orelse return 0;
    return origin.y;
}

/// The first box's border-edge origin in the viewport, transforms ignored: a
/// read on the platform's renderer (6.9 mapRect), as Blink's HTMLImageElement::x
/// reads its layout object's LocalToAbsolutePoint(kIgnoreTransforms). (CSSOM View
/// has it "relative to the initial containing block origin": in Chrome and Firefox
/// what is scrolled moves it, the viewport too.) With no `layout` capability
/// (`-Dplatform-without=layout`) the img has no box.
fn boxOrigin(instance: *runtime.Instance) ?struct { x: i32, y: i32 } {
    const corner = @import("html").layout_reads.mapRect(instance, .{}, .laid_out) orelse return null;
    return .{ .x = scaled(corner.x), .y = scaled(corner.y) };
}

/// CSSOM View 8's "scaled" coordinate as a long: truncated toward zero
/// (Blink's HTMLImageElement::x casts LayoutUnit::ToInt).
fn scaled(value: f64) i32 {
    if (!std.math.isFinite(value)) return 0;
    return @intFromFloat(std.math.clamp(@trunc(value), @as(f64, std.math.minInt(i32)), @as(f64, std.math.maxInt(i32))));
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // HTML 4.8.4.3.2's relevant mutations of an img element's attributes run
    // "update the image data" - however the attribute is set: the IDL
    // setters reflect into the content attributes, and setAttribute.
    @import("dom").attribute_change_steps.install("img", InternalState.node_steps.attribute_changed.?);
    @import("dom").document_fetches.install(.{ .discard = discardRealm, .prepare_abort = prepareDocumentAbort, .abort = abortDocument });
    // HTML 4.12.5.1.9: an img is an image source for a 2D context.
    dom.image_sources.installImageElement(imageUsability, shownImage, shownSize, insteadOfImage, updateTheImageData, dimensionSource, shownFile);
    dom.teardown_sweeps.install(.element_types, &sweepRemaining);
}

/// `dom.teardown_sweeps`: free what the state of every img no exit reached
/// still owns - its requests' URLs and image data, its fetch, its decode()
/// promises - at its Browser's end. A teardown that freed an img's slot
/// without its deinit leaves such a state behind
/// (tests/html/image_fetch_detach_test.zig drops one by hand).
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    Registry.deinitAllAndClear(scope);
}

/// A dimension attribute's value, parsed as a non-negative integer; null
/// when absent or an error.
fn dimensionAttribute(instance: *runtime.Instance, name: []const u8) ?u32 {
    const value = attributeValue(instance, name) orelse return null;
    const parsed = reflection.parseNonNegativeInteger(value) orelse return null;
    return @intCast(@min(parsed, std.math.maxInt(u32)));
}

/// The img's rendered size, when it is being rendered: its content box's, as
/// Blink's HTMLImageElement::LayoutBoxWidth (PhysicalContentBoxRect), WebKit's
/// HTMLImageElement::width (contentBoxRect) and Gecko's
/// nsGenericHTMLElement::GetWidthHeightForImage (GetContentRect) read it. The
/// platform's renderer gives it (contentBox, docs/platform-protocol.md 6.9) -
/// Crane never computes a box itself (D3, the user 2026-11-09 22:21 UTC).
/// HTML's width and height return it only when the image is being rendered;
/// null when it is not - or with no layout at all. Read through
/// html.layout_reads, as every geometry read: from the first one on the
/// layout is told what the page changes (GitHub #862).
fn renderedSize(instance: *runtime.Instance) ?struct { u32, u32 } {
    const box = @import("html").layout_reads.contentBox(instance) orelse return null;
    const zoom = dom.zoom.used(instance);
    return .{ roundedCss(box.content.width / zoom), roundedCss(box.content.height / zoom) };
}

fn roundedCss(value: f64) u32 {
    if (!(value > 0)) return 0;
    return @intFromFloat(@min(@round(value), @as(f64, std.math.maxInt(u32))));
}

/// HTML "check the usability of the image argument" for an img, and its
/// image, with its pixels, when good.
fn imageUsability(instance: *runtime.Instance, space: dom.canvas_colors.Space, when: dom.image_sources.When) dom.image_sources.Usability {
    const image = switch (usableImage(instance)) {
        .image => |image| image,
        .bad => return .bad,
        .invalid_state => return .invalid_state,
    };
    // "Not origin-clean if image's current request's image data is
    // CORS-cross-origin."
    return dom.image_sources.usabilityOf(image, runtime.BrowserScope.ofInstance(instance), space, when);
}

/// The image that the element shows, with its pixels (dom.image_sources `shownImage`).
fn shownImage(instance: *runtime.Instance) dom.image_sources.Usability {
    const internal = getInternal(instance) orelse return .bad;
    if (internal.current.state != .completely_available) return .bad;
    const image = internal.current.image orelse return .bad;
    if (image.width == 0 or image.height == 0) return .bad;
    return dom.image_sources.usabilityOf(image, runtime.BrowserScope.ofInstance(instance), .srgb, .now);
}

/// The file of the image that the element shows (dom.image_sources `imageFile`).
fn shownFile(instance: *runtime.Instance) ?dom.image_sources.File {
    const internal = getInternal(instance) orelse return null;
    if (internal.current.state != .completely_available) return null;
    const image = internal.current.image orelse return null;
    return .{ .encoded = image.encoded orelse return null, .url = internal.current.url, .is_drawing = image.vector, .size = .{ image.width, image.height }, .request = internal.current.generation };
}

/// How large the image is that the element shows, for a layout: nothing is decoded. One that its source names no more stays until the next
/// one is there, as the standard, Chrome and Firefox have it: that it is not the element's any more is for a canvas, and for `complete`
/// (`sourceMoved`).
fn shownSize(instance: *runtime.Instance) ?dom.image_sources.Picture {
    const internal = getInternal(instance) orelse return null;
    if (internal.current.state != .completely_available) return null;
    const image = internal.current.image orelse return null;
    // (Of what an img element represents: a drawing that says of itself that it is 0 wide has a box all the same, which a page may make larger.)
    if (!image.vector and (image.width == 0 or image.height == 0)) return null;
    return naturalSize(instance, image);
}

/// What stands in the place of the image, where the element shows none (HTML 4.8.3, what an img element represents, and 15.4.2, how that is
/// rendered; GitHub #1505).
fn insteadOfImage(instance: *runtime.Instance) dom.image_sources.Instead {
    const alt = borrowedAttribute(instance, "alt");
    // "The src attribute is not set": the text, or nothing.
    if (!hasSource(instance)) return if (alt != null and alt.?.len != 0) .text else .nothing;
    // "The user agent has reason to believe that the image will become available": nobody asked for it yet, or it is on its way, or waits for
    // the page to come near.
    const internal = getInternal(instance) orelse return .nothing;
    if (!internal.complete or internal.pending != null or internal.source_moved or internal.lazy_fetch != null) return .nothing;
    if (internal.current.state != .broken) return .nothing;
    // A sign for one that nobody has a text for, as Chrome and Firefox show one, but where there was no source to ask.
    if (alt == null) return if (internal.current.sourceless) .nothing else .sign;
    return if (alt.?.len == 0) .nothing else .text;
}

fn borrowedAttribute(instance: *runtime.Instance, comptime name: []const u8) ?[]const u8 {
    const data = dom.element_data.of(instance) orelse return null;
    return (dom.element_data.getAttributeByNamespaceAndLocalName(data, null, name) orelse return null).value;
}

/// Whether something names an image for the element: a source of its own, or the `picture` that it is in.
fn hasSource(instance: *runtime.Instance) bool {
    if (borrowedAttribute(instance, "srcset") != null) return true;
    if (borrowedAttribute(instance, "src")) |src| if (src.len != 0) return true;
    const node = dom.instance_bridge.getNodeBase(instance) orelse return false;
    const parent = dom.element_data.ofNode(node.parent_node orelse return false) orelse return false;
    return parent.name.is(.html, "picture");
}

/// The image of "check the usability of the image argument" for an img, as far
/// as its header says.
fn usableImage(instance: *runtime.Instance) union(enum) { image: DecodedImage, bad, invalid_state } {
    const internal = getInternal(instance) orelse return .bad;
    // An image that is no more the element's, while the one its source names now is still to come (`sourceMoved`).
    if (!internal.showsItsSource()) return .bad;
    // A broken current request is an InvalidStateError. One with no source has no image that could be broken: to HTML its
    // request is, and to every browser it is not (Gecko's nsLayoutUtils::SurfaceFromElement, "Treat the empty URI as
    // available instead of broken state"; Blink's and WebKit's request goes with its source, `sourceMoved`).
    if (internal.current.state == .broken) return if (internal.current.sourceless) .bad else .invalid_state;
    // Not fully decodable - its current request not completely available -
    // or a zero natural size: bad.
    //
    // Deviation from the spec text, as the browsers do (golden rule 2): a
    // partial image - completely available, but whose data ended early or
    // was corrupt after its dimensions, so not "fully decodable" (it does
    // not decode "without errors") - is drawn as far as it decoded, not
    // refused. Blink's ImageElementBase::GetSourceImageForCanvas refuses only
    // an image whose resource ErrorOccurred(), which a decode failure after
    // the size never sets, and draws the partially decoded frame; Gecko
    // finishes a frame the data left mid-way (Decoder::CompleteDecode);
    // ImageIO returns the rows it reached (lane imgpart, 2026-10-12).
    if (internal.current.state != .completely_available) return .bad;
    const image = internal.current.image orelse return .bad;
    if (image.width == 0 or image.height == 0) return .bad;
    return .{ .image = image };
}
fn prepareDocumentAbort(document: *runtime.Instance) bool {
    var iter = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return false;
    var canceled = false;
    while (iter.next()) |entry| {
        const internal = entry.internal;
        const link = internal.document orelse continue;
        if (link.instance != document or !link.isLive() or (internal.complete and !internal.event_pending)) continue;
        internal.document_abort_pending = internal.load_generation;
        canceled = true;
    }
    return canceled;
}
fn abortDocument(document: *runtime.Instance) void {
    var iter = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return;
    while (iter.next()) |entry| {
        const internal = entry.internal;
        const generation = internal.document_abort_pending orelse continue;
        const link = internal.document orelse continue;
        if (link.instance != document or !link.isLive()) continue;
        internal.document_abort_pending = null;
        if (generation != internal.load_generation) continue;
        internal.cancelFetch();
        internal.load_generation +%= 1;
        internal.complete = true;
        internal.source_moved = false;
        internal.event_pending = false;
        const instance: *runtime.Instance = @ptrCast(@alignCast(entry.instance));
        // One that was stopped before it began leaves the element as it was, which showed that no picture came (GitHub #1755).
        if (internal.current.state == .broken) naturalSizeChanged(instance);
        // The image that decode()'s promises wait for does not come. (A task does it: the walk stands.)
        settleDecodes(instance, internal, .reject_all);
        internal.releaseLoad(instance);
    }
}
fn discardRealm(realm: runtime.Context) void {
    var iter = Registry.iterator(realm.browserScope() orelse return) orelse return;
    while (iter.next()) |entry| {
        const instance: *runtime.Instance = @ptrCast(@alignCast(entry.instance));
        const internal = entry.internal;
        // An image is given up with the document that it is in ("in the context of document"), and not with the realm that its object was made in: one
        // that a script took out of a frame, or made with the frame's constructor, and put into its own page has its picture there still, and what is on
        // its way comes (Chrome 160, Firefox 162). (That a picture is given up is told nobody here: a document that goes has no layout to hear it.)
        const home = if (interfaces.Node.get_ownerDocument(instance) catch null) |document| document.ctx else instance.ctx;
        if (instance.ctx == realm) {
            settleDecodes(instance, internal, .reject_all);
            if (home != realm) internal.forgetDecodes();
        }
        if (home != realm) continue;
        if (instance.ctx == realm) {
            internal.cancelFetch();
            internal.forgetRequests(instance);
        } else if (internal.complete and !internal.event_pending) {
            // Made in another realm, whose scripts may have it: it keeps its picture (Chrome).
            continue;
        } else internal.cancelFetch();
        internal.load_generation +%= 1;
        internal.complete = true;
        internal.event_pending = false;
        internal.releaseLoad(instance);
    }
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { loading, src, srcset, width, sizes, crossorigin, referrerpolicy };

/// The img element's attribute change steps: its relevant mutations - the
/// src, srcset, width or sizes attributes set, changed or removed (src set
/// to its own value included: that restarts animations, which nothing here
/// keeps), the crossorigin or referrerpolicy attribute's state changed.
///
/// Picture-tree mutations are below; source attributes call the image-sources
/// hook. An image that allows auto-sizes hears of its width by `widthMoved`.
/// The adopting steps are `adoptingSteps`.
fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    // HTML 2.5.7: the lazy load resumption steps "are run ... when their
    // lazy loading attribute is set to the Eager state" - from Lazy to
    // Eager (missing and invalid are Eager). Not a relevant mutation: the
    // deferred update goes on from "fetch the image".
    if (name == .loading) {
        if (isLazyValue(old_value) and !isLazyValue(value)) {
            if (interfaces.Node.get_ownerDocument(element) catch null) |document| dom.lazy_load_observer.stopObserving(document, element);
            resumeLazyFetch(element);
        }
        return;
    }
    if (name == .crossorigin or name == .referrerpolicy) {
        // An enumerated attribute's state: the same value is the same state.
        const same = if (old_value) |o| (if (value) |v| std.ascii.eqlIgnoreCase(o, v) else false) else value == null;
        if (same) return;
    }
    if (hasNothingToUpdate(element)) return;
    updateTheImageData(element);
}

/// Whether "update the image data" would find the img as it leaves it: with no source - no src, no srcset, no picture around it -
/// it makes the current request unavailable and tells nobody, and one that nothing was ever asked of has none. A page gives an
/// img its size before its source, or makes a hundred of them so (`new Image(3, 4)`); each took a microtask and a keep for it.
fn hasNothingToUpdate(element: *runtime.Instance) bool {
    if (getInternal(element) != null) return false;
    const node = dom.node_base.ofState(element.state);
    if (node.parent_node) |parent| if (isPictureNode(parent)) return false;
    const data = dom.element_data.of(element) orelse return false;
    return !dom.element_data.hasAttribute(data, "src") and !dom.element_data.hasAttribute(data, "srcset");
}

/// The img `node` is, when it is an HTML img element. Allocation-free:
/// ordinary img NodeBases have an empty node_name, and ElementData owns their
/// immutable namespace and local name (Q22); getInstance is a field read.
fn imgOf(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != interfaces.Node.get_ELEMENT_NODE()) return null;
    const element: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
    return if (isHtmlElement(element, "img")) element else null;
}

fn isPictureNode(node: *dom.NodeBase) bool {
    if (node.node_type != interfaces.Node.get_ELEMENT_NODE()) return false;
    const element: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return false));
    return isHtmlElement(element, "picture");
}

/// HTML img insertion step 1: "If insertedNode's parent is a picture
/// element", a relevant mutation - update the image data.
fn imgInsertionSteps(node: *dom.NodeBase) bool {
    const element = imgOf(node) orelse return false;
    const parent = node.parent_node orelse return false;
    if (!isPictureNode(parent)) return false;
    updateTheImageData(element);
    return true;
}

/// HTML img removing step 1: removed from a picture parent (oldParent; DOM
/// supplies it to every descendant, and only the removed subtree root has no
/// parent after the removal). Step 2: "set removedNode's last auto-sizes
/// width to null".
fn imgRemovingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    if (imgOf(node)) |element| if (getInternal(element)) |internal| {
        internal.auto_width = null;
    };
    if (node.parent_node != null) return false;
    const parent = old_parent orelse return false;
    const element = imgOf(node) orelse return false;
    if (!isPictureNode(parent)) return false;
    updateTheImageData(element);
    return true;
}

/// HTML img moving step 1. DOM supplies old_parent only for the subtree
/// root; descendants get null. Browser ruling, 2026-10-27 (codex-fetchlater
/// Q27): Chrome 156 and Firefox 158 both reselect in the NEW picture too;
/// Safari 27 did not ship moveBefore. The live HTML text only names
/// oldAncestor. WebKit's HTMLImageElement::movingSteps at 9009501f agrees
/// with the shippers. A same-parent picture updates once.
fn imgMovingSteps(node: *dom.NodeBase, old_parent: ?*dom.NodeBase) bool {
    const previous = old_parent orelse return false;
    const element = imgOf(node) orelse return false;
    const old_picture = isPictureNode(previous);
    const new_picture = if (node.parent_node) |parent| isPictureNode(parent) else false;
    if (old_picture or new_picture) updateTheImageData(element);
    return old_picture or new_picture;
}

/// HTML "update the image data", as far as this engine models it. After a microtask
/// (step 8, the spec's "allowing the task that invoked this algorithm to
/// continue"), a selected source is fetched and its response decoded, or -
/// with none, or one that does not parse - the current request is broken;
/// a task then updates the requests and fires load or error. A newer update
/// cancels an older one (step 9: the generation counter).
///
/// Not modelled, stated: step 14's
/// "same URL as the pending request"
/// shortcut (the update restarts); the partially available state (the image
/// is decoded once its whole body has arrived - and then, when its data
/// ended early or was corrupt after its dimensions, it is a partial image,
/// completely available). Source selection and URL resolution occur after
/// the microtask, against the then-current attributes and document base URL.
fn updateTheImageData(instance: *runtime.Instance) void {
    // A deferred update this one supersedes: its lazy load resumption steps
    // would fetch a request that is no longer the newest (steps 9-10, "if
    // another instance of this algorithm for this img element was started
    // after this instance ... return"). This update sets its own at step 28
    // if it defers too. Chrome's ImageLoader::UpdateFromElement cancels the
    // deferred load the same way.
    abandonLazyFetch(instance);
    // Step 1: "If element's node document is not fully active", the rest
    // waits until it is - for a document with no browsing context (a
    // template's contents, the inert document of a sanitizing fragment
    // parse, DOMParser's and createHTMLDocument's documents), forever: no
    // request, no fetch, no event. Adopting the img into a document with
    // one is a relevant mutation (`adoptingSteps`), which starts a new
    // update there. Blink, Gecko and WebKit load nothing in such a
    // document either (no frame; Gecko's data documents).
    //
    // Not modelled, stated: a document that has a browsing context but is
    // not fully active (an inactive history entry's, a removed iframe's)
    // still loads, as before - nothing here resumes an update when its
    // document becomes fully active again.
    if (!hasBrowsingContext(instance)) return if (!showBroughtImage(instance)) waitForFullyActive(instance);
    dimensionSourceMoved(instance);

    // Steps 3–7: only a plain src can reuse the document's list before
    // the microtask. A responsive source is still selected after step 8.
    if (reuseAvailableImage(instance)) return;

    // Steps 8–12: even a plain src is selected and URL-resolved after the
    // caller's task. A base element inserted in that task affects the URL
    // (WPT image-base-url.html); a later unrelated insertion does not.
    startLoad(instance, .select_source, "") catch |err| log.debug("img: the update did not start: {s}", .{@errorName(err)});
    sourceMoved(instance);
}

/// An update of the image data has begun, and is in flight. Where the element's source names another image than the one it
/// has, that one is not the element's any more: from here, not from step 8's microtask, until the new image is there, a
/// canvas draws nothing of it and `complete` is false. With no source left the element has no image at all, at once.
/// What is seen of the element itself is the old image until then, as the standard has it (`shownImage`; GitHub #2700).
///
/// Deviation from the spec text (golden rule 2; docs/deviations.md), as Chrome and Safari do: "update the image data" leaves
/// the current request, completely available, until the new image has been fetched. A page that sets `src` and draws in the
/// same task means the new picture, and would draw the old one with nothing to tell it; one that asks `complete` whether to
/// wait for the load event would not wait. Blink's ImageLoader::UpdateFromElement clears image_complete_, or the image with an
/// empty source (chromium 067ec1ed116d core/loader/image_loader.cc), and ImageElementBase::GetSourceImageForCanvas draws
/// neither; WebKit's ImageLoader::didUpdateCachedImage takes the new image or none (1fb70662be8d loader/ImageLoader.cpp).
/// Gecko draws the old image until the new one is there, and none where the source is gone.
///
/// The source is chosen again after the microtask, against what the task has done by then (`loadMicrotaskCallback`).
fn sourceMoved(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.source_moved = false;
    // Nothing is in flight, or there is no image that could be taken for the new one.
    if (internal.complete or internal.current.state != .completely_available) return;
    const selected = selectedLoad(instance, .select_source, "");
    defer if (selected.owned_url) instance.ctx.allocator.free(selected.url);
    if (selected.selection == .fetch and std.mem.eql(u8, selected.url, internal.current.url)) return;
    internal.source_moved = true;
    if (selected.selection != .no_source) return;
    endRequests(instance, internal, .unavailable);
    // (Step 12.2 has it go in a task, and so `currentSrc` with it. In Chrome 159, Firefox 162 and Safari 27.3 it is gone at once: [ruling web1-15].)
    internal.current.setUrl(internal.allocator, "");
    naturalSizeChanged(instance);
}

/// HTML update-image-data step 7. The cache holds only complete images;
/// pending fetches remain independent. No fetch or timing entry is made.
fn reuseAvailableImage(instance: *runtime.Instance) bool {
    if (attributeValue(instance, "srcset") != null) return false;
    if (interfaces.Node.get_parentNode(instance) catch null) |parent| {
        if (dom.element_data.of(parent)) |data| {
            if (std.mem.eql(u8, data.localName(), "picture") and
                std.mem.eql(u8, data.namespaceSlice() orelse "", "http://www.w3.org/1999/xhtml")) return false;
        }
    }
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return false;
    const style_engine = dom.style.hooks.engineOf(document) orelse return false;
    const cache = style_engine.availableImages() orelse return false;
    const src = attributeValue(instance, "src") orelse return false;
    if (src.len == 0) return false;
    const allocator = instance.ctx.allocator;
    // Step 7.1: this lookup borrows the resolved URL only for this call.
    // Keep ordinary parsing temporary storage on the stack; long URLs use
    // the context allocator and are freed through the same temporary allocator.
    var parse_memory_buffer: [4096]u8 = undefined;
    var parse_memory: std.heap.BufferFirstAllocator = .init(&parse_memory_buffer, allocator);
    const temporary = parse_memory.allocator();
    const url = (dom.encoding_parse.encodingParseAndSerializeWithAllocator(temporary, instance, src) catch return false) orelse return false;
    defer temporary.free(url);
    const cors = available_images.CorsSetting.fromAttribute(attributeValue(instance, "crossorigin"));
    const origin = if (cors != .none) (dom.document_origin.shareable(document) catch return false) orelse return false else null;
    const image = cache.get(.{ .url = url, .cors = cors, .origin = origin }) orelse return false;
    // Step 7.4.7 retains the URL until its element task. Allocate that owned
    // copy before changing either request; no pointer into parse_memory escapes.
    const task_url = allocator.dupe(u8, url) catch return false;
    var owned_url = true;
    defer if (owned_url) allocator.free(task_url);
    const internal = getOrCreateInternal(instance) catch return false;
    // Retain first: aborting the current request may drop another reference
    // to the very same payload.
    const kept = image.retain();
    internal.cancelFetch();
    internal.endLoadDelay();
    internal.abortPending();
    internal.current.deinit(allocator);
    internal.load_generation += 1;
    internal.complete = true;
    internal.source_moved = false;
    internal.event_pending = false;
    internal.document = same_object.Link.to(document);
    internal.current = .{
        .state = .completely_available,
        .image = kept,
        .generation = internal.load_generation,
        .cors = cors,
        .origin = if (origin) |o| o.retain() else null,
    };
    settleDecodes(instance, internal, .reject_all);
    internal.keepLoad(instance);
    // Step 7.4.7: currentSrc and load are both deferred. queueImageTask
    // owns task_url from here, including failure and cancellation paths.
    owned_url = false;
    queueImageTask(instance, internal.load_generation, .{ .cached = task_url }, allocator);
    return true;
}

/// An img of what is printed in the margins of a sheet (html.print_margins), whose document no window shows and nothing is fetched for: the picture that its `data:` address brings is there at
/// once, and nobody hears of it. False for any other img and any other address.
fn showBroughtImage(instance: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return false;
    if (dom.style.paperOf(document) == null) return false;
    const allocator = instance.ctx.allocator;
    const image = available_images.ofData(allocator, attributeValue(instance, "src") orelse return false) orelse return false;
    const internal = getOrCreateInternal(instance) catch {
        image.release();
        return false;
    };
    waitForFullyActive(instance);
    internal.abortPending();
    internal.current.deinit(allocator);
    internal.current = .{ .state = .completely_available, .image = image, .generation = internal.load_generation };
    dimensionSourceMoved(instance);
    naturalSizeChanged(instance);
    return true;
}

/// Whether `element`'s node document has a browsing context: a window, as
/// `defaultView` answers. One without never becomes fully active.
fn hasBrowsingContext(element: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    return (interfaces.Document.get_defaultView(document) catch null) != null;
}

/// Step 1.1-1.3 for a node document that will never be fully active: this
/// update supersedes every older one ("if another instance of this algorithm
/// for this img element was started after this instance ... return"), so an
/// update in flight is cancelled - its fetch, its event and its keep - and
/// this one goes no further. The requests are left as they are.
fn waitForFullyActive(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    internal.cancelFetch();
    internal.load_generation += 1;
    internal.event_pending = false;
    internal.complete = true;
    internal.releaseLoad(instance);
}

/// The img's adopting steps (HTML 4.8.4.3.2: "The element's adopting steps
/// are run" is a relevant mutation): update the image data in its new
/// document. An img parsed into an inert document loads once it is adopted
/// into one that has a browsing context.
fn adoptingSteps(node: *runtime.Instance, _: ?*runtime.Instance) void {
    updateTheImageData(node);
}

/// `url` parsed against `element`'s base URL (its node document's), and
/// serialized; owned by the element's context allocator, null when it does
/// not parse.
fn resolveAgainstBaseUrl(element: *runtime.Instance, url: []const u8) ?[]const u8 {
    // The shared HTML algorithm supplies both the current base URL and
    // document character encoding; its result belongs to ctx.allocator.
    return @import("html").encoding_parse.encodingParseAndSerialize(element, url) catch null;
}

/// HTML 4.8.4.3.10-12: srcset and sizes parsing and source selection, shared
/// with the speculative HTML parser (html.image_source_selection).
const image_source_selection = @import("html").image_source_selection;
const Srcset = image_source_selection.Srcset;
const ImageSource = image_source_selection.ImageSource;
const sourceTypeSupported = image_source_selection.sourceTypeSupported;

/// HTML 4.8.4.3.8/12 followed by 4.8.4.3.7. Choose the smallest density
/// at least the environment's resolution, otherwise the largest density.
/// Equal densities keep the first URL (selection step 1). This streaming
/// choice is equivalent to deduplicating and sorting the entire set.
fn selectImageSource(instance: *runtime.Instance) ?ImageSource {
    var set = sourceSet(instance) orelse return null;
    return set.select();
}

fn sourceSet(instance: *runtime.Instance) ?image_source_selection.SourceSet {
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return null;
    const environment = dom.style.hooks.mediaValues(document);
    const auto = autoWidth(instance);
    // 4.8.4.3.9 steps 5.7-9: a source without sizes goes by those of the img, as in Safari 27.3; Chrome 160 and Firefox 162 have it so far for `auto` alone, and 100vw else.
    if (supplyingSource(instance, &environment)) |source|
        return .{ .allocator = instance.ctx.allocator, .srcset = .{ .input = attributeValue(source, "srcset") orelse "" }, .sizes = attributeValue(source, "sizes") orelse attributeValue(instance, "sizes") orelse "", .auto = auto, .environment = environment };
    // Step 5.1: reaching the img uses its own attributes and fallback src.
    return .{ .allocator = instance.ctx.allocator, .default_source = attributeValue(instance, "src") orelse "", .srcset = .{ .input = attributeValue(instance, "srcset") orelse "" }, .sizes = attributeValue(instance, "sizes") orelse "", .auto = auto, .environment = environment };
}

/// HTML 4.8.4.3: "an img element allows auto-sizes if its loading attribute is in the Lazy state, and its sizes attribute's value is "auto" (ASCII case-insensitive), or starts with "auto,"".
fn allowsAutoSizes(instance: *runtime.Instance) bool {
    const given = attributeValue(instance, "sizes") orelse return false;
    return std.ascii.startsWithIgnoreCase(given, "auto") and (given.len == 4 or given[4] == ',') and isLazy(instance);
}

/// What `auto` is in a `sizes` that this image goes by, as far as a frame has told it (`dom.auto_sizes`); null where it is ignored.
fn autoWidth(instance: *runtime.Instance) ?f64 {
    const internal = getInternal(instance) orelse return null;
    if (internal.auto_width == null) return null;
    return if (allowsAutoSizes(instance)) internal.auto_width else null;
}

/// "The element starts being rendered, or its concrete object size width changes" (HTML 4.8.4.3.2): a file is chosen for this width, where the one that it has, or that is on its way, is too
/// small for it. (A larger one is kept, as in Chrome 160: "select an image source" is "in an implementation-defined manner", and the smaller file is one more to load. Firefox 162 and Safari
/// 27.3 load it. The same file for another width sends no load event, as in Chrome and Safari, for the flag *maybe omit events* is set; Firefox sends one for each width.)
fn widthMoved(instance: *runtime.Instance, width: f64) bool {
    if (!allowsAutoSizes(instance)) return false;
    const internal = getInternal(instance) orelse return false;
    if (internal.auto_width) |last| if (last == width) return true;
    internal.auto_width = width;
    const request = if (internal.pending) |*pending| pending else &internal.current;
    const selected = selectedLoad(instance, .select_source, "");
    defer if (selected.owned_url) instance.ctx.allocator.free(selected.url);
    if (selected.selection != .fetch) return true;
    const is_same = std.mem.eql(u8, selected.url, request.url);
    // (Its density for the new width.)
    const density = if (is_same) selected.density else if (request.auto_width) |before| (if (width > 0 and before > 0) request.pixel_density * before / width else 0) else 0;
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return true;
    if (is_same or density >= dom.style.hooks.mediaValues(document).resolution) {
        request.auto_width = width;
        if (request.pixel_density == density) return true;
        request.pixel_density = density;
        if (request.available()) naturalSizeChanged(instance);
        return true;
    }
    if (internal.lazy_fetch) |*lazy| {
        fetchOther(instance, internal, lazy, request, &selected);
        return true;
    }
    updateTheImageData(instance);
    return true;
}

/// Whether the img "uses srcset or picture" (HTML 4.8.4.3): which file is its own may be another question in another environment.
fn usesSrcsetOrPicture(instance: *runtime.Instance) bool {
    return attributeValue(instance, "srcset") != null or pictureParent(instance) != null;
}

/// HTML 4.8.4.3.13, "reacting to environment changes": the window's size, its resolution or another thing that a media query asks for is another one (`dom.environment_images`). False where the
/// image is not to hear of the next one. What the text leaves to the browser:
/// - A file that is sharp enough for the new environment stays, if it is one of those to choose from still: the smaller one is one more to load (Chrome, Firefox and Safari: WPT
///   avoid-reload-on-resize.html).
/// - An update of the image that is on its way begins again with the other file, where the text lets it go on with the one that it has: that one would stay then until the next change.
/// The old image is shown until the new one is there, and stays where that cannot be had, which nobody is told (16.1, 18).
fn environmentMoved(instance: *runtime.Instance) bool {
    if (!usesSrcsetOrPicture(instance)) return false;
    const internal = getInternal(instance) orelse return false;
    if (!hasBrowsingContext(instance)) return true;
    const request = if (internal.pending) |*pending| pending else &internal.current;
    // An update that has chosen nothing yet chooses for this environment.
    if (request.generation != internal.load_generation) return true;
    dimensionSourceMoved(instance);
    // 3-8.
    const selected = selectedLoad(instance, .select_source, "");
    defer if (selected.owned_url) instance.ctx.allocator.free(selected.url);
    if (selected.selection != .fetch) return true;
    const own_density: ?f64 = if (std.mem.eql(u8, selected.url, request.url)) selected.density else if (request.state == .broken) null else densityOf(instance, request.url);
    if (own_density) |density| if (density == selected.density or density >= dom.style.hooks.mediaValues((interfaces.Node.get_ownerDocument(instance) catch null) orelse return true).resolution) {
        if (request.pixel_density == density) return true;
        request.pixel_density = density;
        request.auto_width = autoWidth(instance);
        if (request.available()) naturalSizeChanged(instance);
        return true;
    };
    if (internal.lazy_fetch) |*lazy| {
        fetchOther(instance, internal, lazy, request, &selected);
        return true;
    }
    // (Its load event has not been: this is the update that the page waits for.)
    if ((!internal.complete or internal.event_pending) and internal.environment_generation != internal.load_generation) {
        updateTheImageData(instance);
        return true;
    }
    // The environment of before is back while the other file is on its way.
    if (internal.pending != null and internal.current.available() and std.mem.eql(u8, selected.url, internal.current.url)) {
        internal.cancelFetch();
        internal.load_generation += 1;
        internal.current.generation = internal.load_generation;
        internal.event_pending = false;
        internal.complete = true;
        internal.abortPending();
        internal.releaseLoad(instance);
        return true;
    }
    loadForEnvironment(instance, internal, &selected) catch |err| log.debug("img: the other file was not asked for: {s}", .{@errorName(err)});
    return true;
}

/// How dense the file at `url` is among those that `instance` chooses from now; null where it is none of them.
fn densityOf(instance: *runtime.Instance, url: []const u8) ?f64 {
    var set = sourceSet(instance) orelse return null;
    while (set.next()) |candidate| {
        const resolved = resolveAgainstBaseUrl(instance, candidate.url) orelse continue;
        defer instance.ctx.allocator.free(resolved);
        if (std.mem.eql(u8, resolved, url)) return candidate.density;
    }
    return null;
}

/// 9-18 of 4.8.4.3.13: a request for `selected`, beside the image that there is.
fn loadForEnvironment(instance: *runtime.Instance, internal: *InternalState, selected: *const SelectedLoad) !void {
    internal.cancelFetch();
    internal.event_pending = false;
    internal.load_generation += 1;
    internal.environment_generation = internal.load_generation;
    internal.complete = false;
    if (internal.current.state == .broken) naturalSizeChanged(instance);
    internal.keepLoad(instance);
    const generation = internal.load_generation;
    errdefer {
        internal.abortPending();
        internal.complete = true;
        releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), generation);
    }
    makeImageRequest(instance, internal, selected.url, generation, selected.density);
    try startImageFetch(instance, selected.url, generation, null);
}

/// Nothing of the update that `lazy` is of has gone out yet: it is for `selected` now.
fn fetchOther(instance: *runtime.Instance, internal: *InternalState, lazy: *LazyFetch, request: *ImageRequest, selected: *const SelectedLoad) void {
    const url = lazy.allocator.dupe(u8, selected.url) catch return;
    lazy.allocator.free(lazy.url);
    lazy.url = url;
    request.setUrl(internal.allocator, selected.url);
    request.pixel_density = selected.density;
    request.auto_width = autoWidth(instance);
}

/// HTML 4.8.4.3.9 steps 2–5: the first eligible preceding source in a
/// picture supplies the set, or null where the image itself does. Other
/// images and non-source children do not stop the scan. WebKit
/// HTMLImageElement::bestFitSourceFromPictureElement
/// (9009501f68d682d9433641b9b926b083ee073b79) uses this same ordering.
fn supplyingSource(instance: *runtime.Instance, environment: *const dom.style.css.media_queries.MediaValues) ?*runtime.Instance {
    const picture = pictureParent(instance) orelse return null;
    var child = interfaces.Node.get_firstChild(picture) catch null;
    while (child) |source| : (child = interfaces.Node.get_nextSibling(source) catch null) {
        if (source == instance) break;
        if (!isHtmlElement(source, "source")) continue;
        var candidates: Srcset = .{ .input = attributeValue(source, "srcset") orelse continue };
        if (candidates.next() == null) continue; // steps 3–5
        if (attributeValue(source, "media")) |media| {
            var query = dom.style.css.media_queries.MediaQueryList.parse(instance.ctx.allocator, media) catch continue;
            defer query.deinit();
            if (!query.matches(environment)) continue;
        }
        if (attributeValue(source, "type")) |mime| if (!sourceTypeSupported(instance.ctx.allocator, mime)) continue;
        return source;
    }
    return null;
}

/// HTML 4.8.4.3.9 steps 4.1 and 5.12: the image's *dimension attribute source* is the source that supplies the set, where that has a width
/// or a height, and else the image itself, for which this is null.
fn chooseDimensionSource(instance: *runtime.Instance) ?*runtime.Instance {
    const picture = pictureParent(instance) orelse return null;
    // Few pictures say how large their images are, and the sources of the others are not looked at for it.
    var child = interfaces.Node.get_firstChild(picture) catch null;
    while (child) |source| : (child = interfaces.Node.get_nextSibling(source) catch null) {
        if (source == instance) return null;
        if (isHtmlElement(source, "source") and hasDimensions(source)) break;
    } else return null;
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return null;
    const source = supplyingSource(instance, &dom.style.hooks.mediaValues(document)) orelse return null;
    return if (hasDimensions(source)) source else null;
}

fn hasDimensions(source: *runtime.Instance) bool {
    return attributeValue(source, "width") != null or attributeValue(source, "height") != null;
}

/// The sources of the image are others, or what they say: so may its dimension attribute source be. The specification sets it when it chooses
/// the source, after the microtask of "update the image data" step 8; here it is set when the update begins, so that a style which the same
/// task reads has the numbers of the new source, as in Chrome, Firefox and Safari (WPT picture-aspect-ratio.html).
fn dimensionSourceMoved(instance: *runtime.Instance) void {
    const source = chooseDimensionSource(instance);
    const internal = getInternal(instance) orelse made: {
        if (source == null) return;
        break :made getOrCreateInternal(instance) catch |err| return log.debug("img: it keeps its own width and height: {s}", .{@errorName(err)});
    };
    if (source == null and internal.dimension_source == null) return;
    internal.dimension_source = if (source) |chosen| .to(chosen) else null;
    // (The same one may have another width.)
    dom.style.hintsChanged(instance);
}

fn dimensionSource(instance: *runtime.Instance) ?*runtime.Instance {
    const link = (getInternal(instance) orelse return null).dimension_source orelse return null;
    return if (link.isLive()) link.instance else null;
}

fn isHtmlElement(instance: *runtime.Instance, local_name: []const u8) bool {
    const data = dom.element_data.of(instance) orelse return false;
    return std.mem.eql(u8, data.localName(), local_name) and
        std.mem.eql(u8, data.namespaceSlice() orelse "", "http://www.w3.org/1999/xhtml");
}

fn pictureParent(instance: *runtime.Instance) ?*runtime.Instance {
    const parent = (interfaces.Node.get_parentNode(instance) catch null) orelse return null;
    return if (isHtmlElement(parent, "picture")) parent else null;
}

const SelectedLoad = struct {
    selection: Selection,
    url: []const u8,
    density: f64 = 1,
    owned_url: bool = false,
};

fn selectedLoad(instance: *runtime.Instance, selection: Selection, url: []const u8) SelectedLoad {
    if (selection != .select_source) return .{ .selection = selection, .url = url };
    // The ordinary src path needs neither candidate parsing nor the media
    // environment. Its result is still resolved after the microtask.
    const source: ImageSource = if (attributeValue(instance, "srcset") != null or pictureParent(instance) != null)
        selectImageSource(instance) orelse return .{ .selection = .no_source, .url = "" }
    else blk: {
        const src = attributeValue(instance, "src") orelse return .{ .selection = .no_source, .url = "" };
        if (src.len == 0) return .{ .selection = .no_source, .url = "" };
        break :blk .{ .url = src, .density = 1 };
    };
    const resolved = resolveAgainstBaseUrl(instance, source.url) orelse return .{ .selection = .bad_url, .url = source.url };
    return .{ .selection = .fetch, .url = resolved, .density = source.density, .owned_url = true };
}

/// Start an update of `instance`'s image data, superseding any in flight.
///
/// 1. Queue a microtask to run the rest - so `img.onload = fn` set after
///    `img.src = url` still hears the event.
/// 2. The microtask updates the requests and fetches the image, or breaks
///    the current request; a task applies the outcome and fires the event.
/// 3. A generation counter cancels an update a newer one superseded.
fn startLoad(instance: *runtime.Instance, selection: Selection, url_str: []const u8) !void {
    const allocator = instance.ctx.allocator;

    // Step 9's "another instance of this algorithm started after this one":
    // a new generation cancels the older update's fetch and task.
    const internal = try getOrCreateInternal(instance);
    internal.cancelFetch();
    internal.document = if (interfaces.Node.get_ownerDocument(instance) catch null) |document| same_object.Link.to(document) else null;
    internal.event_pending = false;
    internal.load_generation += 1;
    internal.complete = false; // Mark as loading
    // What stood in the place of a picture that did not come goes while this one may (`insteadOfImage`). An attribute that changed says so to
    // the layout, and a source of the element's `picture` does not.
    if (internal.current.state == .broken) naturalSizeChanged(instance);
    // HTML keeps the element while update-the-image-data is running, even
    // when disconnected. Cancellation and the event's completed task end it.
    internal.keepLoad(instance);
    errdefer {
        internal.complete = true;
        releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), internal.load_generation);
    }
    const current_generation = internal.load_generation;
    // Steps 24 and 26: an update that fetches an eager img's image delays
    // its node document's load event until the task that fires load or
    // error has run (`releaseLoad`). Taken now, when the update is invoked,
    // not when the fetch starts after the microtask: Blink's ImageLoader
    // takes it in UpdateFromElement (delay_until_do_update_from_element_)
    // and holds it through the fetch and the event, so "the end" - which
    // can reach step 8 before the microtask has run - waits for the image.
    const has_src = if (attributeValue(instance, "src")) |src| src.len > 0 else false;
    const may_fetch = selection == .fetch or (selection == .select_source and
        (attributeValue(instance, "srcset") != null or has_src or pictureParent(instance) != null));
    if (may_fetch and !isLazy(instance)) {
        if (internal.document) |document| {
            if (dom.document_lifecycle.load_delay_traced) dom.document_lifecycle.load_delay_log.debug("{d} ms img {x} delays doc {x}: {s}", .{ dom.document_lifecycle.loadDelayTraceMs(), @intFromPtr(internal), @intFromPtr(document.instance), url_str[0..@min(url_str.len, 200)] });
            internal.delayLoad(document.instance);
        }
    }

    // Step 8: Queue a microtask for the rest of the algorithm.
    const event_loop = instance.ctx.getOptionalEventLoop() orelse {
        // No event loop - fall back to synchronous loading (for tests without event loop)
        performSynchronousLoad(instance, selection, url_str, current_generation);
        return;
    };

    // Allocate context for the microtask
    const url_copy = try allocator.dupe(u8, url_str);
    errdefer allocator.free(url_copy);

    const ctx = try allocator.create(LoadMicrotaskContext);
    ctx.* = .{
        .instance = instance,
        .realm = instance.ctx,
        .instance_generation = runtime.SlabAllocator.generationOf(instance),
        .generation = current_generation,
        .selection = selection,
        .url = url_copy,
        .allocator = allocator,
        .location = queuingLocation(instance, internal, allocator),
    };

    // Queue microtask, on the element's window agent's queue (Microtask.realm):
    // the update can start outside any script - the parser's insertion, the
    // host's DOM edit - where no realm is current (lane bfh1).
    event_loop.queueMicrotask(.{
        .callback = &loadMicrotaskCallback,
        .context = ctx,
        .drop = &loadMicrotaskDropped,
        .realm = instance.ctx,
    });
}

/// Where the running script is as step 8 queues its microtask - the
/// location CSP violations of the request the microtask makes report (CSP
/// 2.4.1 step 2 finds no running script by then; fetch.internal
/// .InternalRequest.csp_violation_location). Gecko's ImageLoadTask captures
/// JSCallingLocation::Get() in its constructor, when it is queued, and Run()
/// installs it as JSCallingLocation::AutoFallback around LoadSelectedImage
/// (dom/base/nsImageLoadingContent.cpp); WebKit requests the image while the
/// script runs. Null when no script runs, or the engine cannot say.
///
/// Captured only when the node document's CSP list is not empty at queue
/// time: a document without a policy then has no violation to locate, and
/// the capture walks the engine's stack and copies the script's URL on every
/// `src` set (the integrator's ruling, 2026-11-12). The one case this misses,
/// stated: a script that sets `src` and then inserts a
/// `<meta http-equiv=Content-Security-Policy>` before the microtask runs -
/// that violation reports no location, as Chrome reports none for any
/// image's (wpt.fyi 24ddf405a0: securitypolicyviolation-block-image.sub.html
/// "sourceFile ''") and CSP 2.4.1 step 2's text gives none once the script
/// has returned.
fn queuingLocation(instance: *runtime.Instance, internal: *InternalState, allocator: std.mem.Allocator) ?engine.ScriptLocation {
    const document = internal.document orelse return null;
    if (dom.csp_violations.documentCspList(document.instance).isEmpty()) return null;
    const agent = instance.ctx.agent orelse return null;
    return engine.runningScriptLocation(agent, allocator) catch null;
}

/// Step 24: the img's lazy loading attribute is in the Lazy state - its
/// value "lazy", ASCII case-insensitive. Missing or any other value is the
/// Eager state (the attribute's missing and invalid value default).
fn isLazy(instance: *runtime.Instance) bool {
    return isLazyValue(attributeValue(instance, "loading"));
}

/// Whether a loading attribute value is in the Lazy state.
fn isLazyValue(value: ?[]const u8) bool {
    return std.ascii.eqlIgnoreCase(value orelse return false, "lazy");
}

/// Steps 11 and 13 after the microtask: the current request is broken and
/// both requests are aborted; the task sets the current URL and fires error.
/// `sourceless`: step 11's, an element with no source.
fn breakCurrentRequest(instance: *runtime.Instance, internal: *InternalState, sourceless: bool) void {
    internal.source_moved = false;
    endRequests(instance, internal, .broken);
    internal.current.sourceless = sourceless;
    // It shows its text, or the sign for a picture, from now on (`insteadOfImage`), and showed neither while a source was looked for
    // (GitHub #1755). And a script may have asked for the old picture's size since the source is another one (GitHub #1641).
    naturalSizeChanged(instance);
}

/// Both requests are aborted, and the current one is `state`.
fn endRequests(instance: *runtime.Instance, internal: *InternalState, state: RequestState) void {
    internal.abortPending();
    internal.current.forgetImage(internal.allocator);
    internal.current.state = state;
    internal.current.generation = internal.load_generation;
    // The current request changed: decode() promises waiting on it reject.
    settleDecodes(instance, internal, .reject_all);
}

/// Steps 16-18: abort the pending request; a new image request for
/// `url`, which is the current request if the current one is unavailable
/// or broken, else the pending request.
fn makeImageRequest(instance: *runtime.Instance, internal: *InternalState, url: []const u8, generation: u64, density: f64) void {
    internal.source_moved = false;
    internal.abortPending();
    var request: ImageRequest = .{ .generation = generation, .pixel_density = density, .auto_width = autoWidth(instance) };
    request.setUrl(internal.allocator, url);
    request.cors = available_images.CorsSetting.fromAttribute(attributeValue(instance, "crossorigin"));
    if (request.cors != .none) if (interfaces.Node.get_ownerDocument(instance) catch null) |document| {
        if (dom.document_origin.shareable(document) catch null) |origin| request.origin = origin.retain();
    };
    if (internal.current.state == .unavailable or internal.current.state == .broken) {
        internal.current.deinit(internal.allocator);
        internal.current = request;
        // The current request changed.
        settleDecodes(instance, internal, .reject_all);
    } else {
        internal.pending = request;
        // Stated golden rule 2 deviation from decode() step 2.3, which
        // rejects only when "this img element's current request changes or
        // is mutated" - not yet, while the new request is the pending one
        // ([ruling imgdecode1-2]). With the decode in parallel, that makes
        // a waiting decode() race the new request's load: it resolves if
        // its decode ends first and rejects if the new image arrives first.
        // Blink and WebKit reject at once, when the request for different
        // content starts: Blink's ImageLoader::DoUpdateFromElement ("if
        // (old_image_content != new_image_content) RejectPendingDecodes"),
        // WebKit's ImageLoader::didUpdateCachedImage ("Aborted by source
        // change."). Gecko follows the spec text, with its race
        // (nsImageLoadingContent::MaybeAgeRequestGeneration ages the
        // generation only when the pending request becomes current). The
        // majority, which is deterministic: the promises reject now and
        // the decode is canceled (`settleDecodes`). The same content reused
        // from the list of available images is unchanged
        // (`reuseAvailableImage`).
        settleDecodes(instance, internal, .reject_all);
    }
}

/// The img's natural size moved - its current request became completely
/// available (or broken) - which no layout input revision sees: the
/// renderer lays the document out again on its next read (protocol 6.9
/// invalidateLayout, as Blink's LayoutImage::ImageChanged sets
/// NeedsLayout; GitHub #511), and an observer of the page hears of it.
fn naturalSizeChanged(instance: *runtime.Instance) void {
    @import("html").layout_reads.invalidate(instance);
}

/// The task's first half, for update `generation`: apply `outcome` to the
/// requests (step 27's tasks; steps 11 and 13's). Returns whether the
/// event fires.
fn applyOutcome(instance: *runtime.Instance, internal: *InternalState, generation: u64, outcome: *Outcome) bool {
    const is_pending = if (internal.pending) |pending| pending.generation == generation else false;
    switch (outcome.*) {
        .loaded => |image| {
            // "If image request is the pending request, abort the image
            // request for the current request, upgrade the pending request
            // to the current request"; then "set image request to the
            // completely available state".
            if (is_pending) {
                internal.current.deinit(internal.allocator);
                internal.current = internal.pending.?;
                internal.pending = null;
                settleDecodes(instance, internal, .reject_all);
            }
            internal.current.forgetImage(internal.allocator);
            internal.current.image = image;
            internal.current.state = .completely_available;
            naturalSizeChanged(instance);
            // Step 27's final task, before load: add the image under the
            // request's snapshotted key, with ignore-higher-layer-caching.
            if (internal.current.cors == .none or internal.current.origin != null) {
                if (interfaces.Node.get_ownerDocument(instance) catch null) |document| {
                    if (dom.style.hooks.engineOf(document)) |style_engine| {
                        if (style_engine.ensureAvailableImages()) |cache| {
                            cache.put(.{ .url = internal.current.url, .cors = internal.current.cors, .origin = internal.current.origin }, image) catch {};
                        } else |_| {}
                    }
                }
            }
            outcome.* = .broken; // the image is the request's now
            // decode() step 2.3: the current request became completely
            // available - decode the image for the promises waiting on it.
            decodeCurrent(instance, internal);
            return true;
        },
        .broken => {
            // "Set image request's state to broken, abort the image request
            // for the current request and the pending request, upgrade the
            // pending request to the current request if image request is
            // the pending request".
            // (4.8.4.3.13, 18: one that another environment asked for goes, and nothing else is different.)
            const asked_by_environment = internal.environment_generation == generation;
            if (asked_by_environment and is_pending) {
                internal.abortPending();
                return false;
            }
            if (is_pending) {
                internal.current.deinit(internal.allocator);
                internal.current = internal.pending.?;
                internal.pending = null;
            }
            internal.abortPending();
            internal.current.forgetImage(internal.allocator);
            internal.current.state = .broken;
            naturalSizeChanged(instance);
            settleDecodes(instance, internal, .reject_all);
            return !asked_by_environment;
        },
        .no_request => |n| {
            // "Change the current request's current URL to" the empty string
            // (step 11) or the selected source (step 13).
            internal.current.setUrl(internal.allocator, n.url);
            // Step 11: a src attribute or responsive source set. (An empty srcset is none, and is no error in Chrome 159, Firefox 162 and Safari 27.3; the text has each that is there: [ruling web1-15].)
            if (n.only_with_src) return attributeValue(instance, "src") != null or (if (attributeValue(instance, "srcset")) |set| set.len != 0 else false);
            return true;
        },
        .cached => |url| {
            internal.current.setUrl(internal.allocator, url);
            return true;
        },
    }
}

/// Fallback synchronous load for environments without event loop (tests)
fn performSynchronousLoad(instance: *runtime.Instance, selection: Selection, url_str: []const u8, generation: u64) void {
    const allocator = instance.ctx.allocator;

    // Check if this load was superseded
    const internal = getInternal(instance) orelse return;
    if (internal.load_generation != generation) {
        return; // Cancelled by a newer load
    }
    defer releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), generation);

    const selected = selectedLoad(instance, selection, url_str);
    defer if (selected.owned_url) allocator.free(selected.url);
    var outcome: Outcome = switch (selected.selection) {
        .no_source, .bad_url => blk: {
            breakCurrentRequest(instance, internal, selected.selection == .no_source);
            const url = allocator.dupe(u8, selected.url) catch return;
            break :blk .{ .no_request = .{ .url = url, .only_with_src = selected.selection == .no_source } };
        },
        .fetch => blk: {
            makeImageRequest(instance, internal, selected.url, generation, selected.density);
            var fetch_result = fetch.webidl.globalFetch(allocator, .{ .url = selected.url }, .{});
            defer fetch_result.deinit();
            // Check generation again after fetch (may have been cancelled during fetch)
            if (internal.load_generation != generation) return;
            break :blk switch (fetch_result) {
                .response => |response| decodeResponse(response.internal, instance),
                .err => .broken,
            };
        },
        .select_source => invariant.fail(@src(), "selectedLoad resolves select-source"),
    };
    defer outcome.deinit(allocator);

    // Mark as complete
    internal.complete = true;

    // Fire event synchronously (fallback behavior)
    const event_type = outcome.eventType();
    if (applyOutcome(instance, internal, generation, &outcome)) {
        fireEventOnElement(instance, @tagName(event_type)) catch {};
    }
}

/// Microtask callback - runs the "update the image data" algorithm
/// This executes after the current script completes but before the next task
/// The update's microtask will never run (Microtask.drop): the image it
/// would have loaded is loaded by nothing, so its delay of the load event
/// and its keep end with it - unless the element's realm ended already, and
/// they with it.
fn loadMicrotaskDropped(data: ?*anyopaque) void {
    const ctx: *LoadMicrotaskContext = @ptrCast(@alignCast(data.?));
    defer ctx.deinit();
    // Realm first: its teardown may already have freed the slab ledger.
    if (!ctx.realm.hasEngine()) return;
    if (runtime.SlabAllocator.generationOf(ctx.instance) != ctx.instance_generation) return;
    const internal = getInternal(ctx.instance) orelse return;
    if (internal.load_generation == ctx.generation) internal.releaseLoad(ctx.instance);
}

fn loadMicrotaskCallback(data: ?*anyopaque) void {
    const ctx: *LoadMicrotaskContext = @ptrCast(@alignCast(data.?));
    defer ctx.deinit();

    const instance = ctx.instance;
    if (runtime.SlabAllocator.generationOf(instance) != ctx.instance_generation) return;
    const generation = ctx.generation;
    const allocator = ctx.allocator;

    // Step 9: superseded by a newer update.
    const internal = getInternal(instance) orelse return;
    if (internal.load_generation != generation) {
        return; // Cancelled
    }

    const selected = selectedLoad(instance, ctx.selection, ctx.url);
    defer if (selected.owned_url) allocator.free(selected.url);
    if (usesSrcsetOrPicture(instance)) if (interfaces.Node.get_ownerDocument(instance) catch null) |document| dom.environment_images.watch(document, instance, &environmentMoved);
    switch (selected.selection) {
        // Steps 11 and 13.
        .no_source, .bad_url => {
            breakCurrentRequest(instance, internal, selected.selection == .no_source);
            internal.complete = true;
            const url = allocator.dupe(u8, selected.url) catch {
                queueImageTask(instance, generation, .broken, allocator);
                return;
            };
            queueImageTask(instance, generation, .{ .no_request = .{ .url = url, .only_with_src = selected.selection == .no_source } }, allocator);
        },
        .fetch => {
            // Steps 16-18.
            makeImageRequest(instance, internal, selected.url, generation, selected.density);
            if (allowsAutoSizes(instance)) if (interfaces.Node.get_ownerDocument(instance) catch null) |document| dom.auto_sizes.watch(document, instance, &widthMoved);
            // Step 27, "let delay load event be true if the img's lazy
            // loading attribute is in the Eager state, or if scripting is
            // disabled for the img": taken when the update started
            // (`startLoad`, `isLazy`), as Blink takes it. Step 28: a lazy
            // img defers the fetch to its lazy load resumption steps.
            if (deferFetch(instance, internal, selected.url, generation, &ctx.location)) return;
            // Step 29, "fetch the image" - "in parallel": the image request
            // is fetched without blocking the event loop; its response
            // arrives from the loop's network step (ImageFetch). One that
            // cannot start is an error.
            startImageFetch(instance, selected.url, generation, ctx.location) catch |err| {
                log.debug("img: the fetch did not start: {s}", .{@errorName(err)});
                internal.complete = true;
                queueImageTask(instance, generation, .broken, allocator);
            };
        },
        .select_source => invariant.fail(@src(), "selectedLoad resolves select-source"),
    }
}

/// HTML "update the image data" step 28 for `instance`'s update
/// `generation` fetching `url`: "If the will lazy load element steps given
/// the img return true: 1. Set the img's lazy load resumption steps to the
/// rest of this algorithm starting with the step labeled fetch the image.
/// 2. Start intersection-observing a lazy loading element for element. 3.
/// Return." True when it deferred; the steps take `location` (the
/// microtask's, moved). Out of memory it does not defer: the image loads
/// at once rather than never.
///
/// The update is not in flight while it waits: its keep of the element ends
/// (as a deferred iframe keeps nothing), and the observer's weak target
/// keeps nothing either; the resumption steps take the keep again. The
/// lazy load intersection observer holds an img to the media distance,
/// Chrome's (dom.lazy_load_observer; LazyImageHelper::ShouldDeferImageLoad
/// and LazyLoadMediaObserver, [rulings lazy635-2, lazy635-7]): one with no
/// box - display:none - never loads, as Chrome 159, Firefox 161 and Safari
/// 27.3 leave it (probe 2026-12-19, tmp/probes/lazy635 out/r3.jsonl).
fn deferFetch(instance: *runtime.Instance, internal: *InternalState, url: []const u8, generation: u64, location: *?engine.ScriptLocation) bool {
    // HTML 2.5.7 "will lazy load element steps": 1. false when scripting
    // is disabled for the element; 2. true in the Lazy state; 3. false.
    if (!dom.lazy_load_observer.willLazyLoad(instance)) return false;
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return false;
    const allocator = instance.ctx.allocator;
    const owned_url = allocator.dupe(u8, url) catch return false;
    // 1.
    internal.clearLazyFetch();
    internal.lazy_fetch = .{ .url = owned_url, .generation = generation, .location = location.*, .allocator = allocator };
    location.* = null;
    // 2.
    if (!dom.lazy_load_observer.startObservingFor(document, instance, .resume_steps, &resumeLazyFetch)) {
        // The steps are kept, with the location, for the fetch now.
        const lazy = internal.lazy_fetch.?;
        internal.lazy_fetch = null;
        location.* = lazy.location;
        allocator.free(lazy.url);
        return false;
    }
    // 3. The update waits: nothing is in flight, and nothing is pending.
    internal.complete = true;
    releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), generation);
    return true;
}

/// The img's lazy load resumption steps, taken and invoked (HTML 2.5.7: the
/// lazy load intersection observer's callback steps 7.1-7.2, run from
/// dom.lazy_load_observer, and the loading attribute changed to Eager): "Let
/// resumptionSteps be the img's lazy load resumption steps. If
/// resumptionSteps is null, then return. Set the img's lazy load resumption
/// steps to null. Invoke resumptionSteps" - "update the image data" from
/// step 29, "fetch the image", for the update it deferred, unless a newer
/// update superseded it.
fn resumeLazyFetch(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    const lazy = internal.lazy_fetch orelse return;
    internal.lazy_fetch = null;
    defer lazy.deinit();
    // Steps 9-10's check: a newer update started; this one returns.
    if (internal.load_generation != lazy.generation) return;
    // The update is in flight again, and keeps the element as it did.
    internal.complete = false;
    internal.keepLoad(instance);
    // Step 29: "fetch the image".
    startImageFetch(instance, lazy.url, lazy.generation, lazy.location) catch |err| {
        log.debug("img: the deferred fetch did not start: {s}", .{@errorName(err)});
        internal.complete = true;
        queueImageTask(instance, lazy.generation, .broken, instance.ctx.allocator);
    };
}

/// A deferred update superseded (`updateTheImageData`): its lazy load
/// resumption steps go, and the observer lets the element go.
fn abandonLazyFetch(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    if (internal.lazy_fetch == null) return;
    internal.clearLazyFetch();
    if (interfaces.Node.get_ownerDocument(instance) catch null) |document| dom.lazy_load_observer.stopObserving(document, instance);
}

/// Queue the task that applies `outcome` to `instance`'s requests and fires
/// its event, for the update `generation` names (a newer update cancels it
/// when it runs). The task owns `outcome` from here.
fn queueImageTask(instance: *runtime.Instance, generation: u64, outcome: Outcome, allocator: std.mem.Allocator) void {
    var owned = outcome;
    if (getInternal(instance)) |internal| internal.event_pending = true;
    if (instance.ctx.getOptionalEventLoop() == null) {
        // No event loop - apply and fire synchronously as fallback
        defer owned.deinit(allocator);
        defer releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), generation);
        const internal = getInternal(instance) orelse return;
        internal.event_pending = false;
        const event_type = owned.eventType();
        if (applyOutcome(instance, internal, generation, &owned)) fireEventOnElement(instance, @tagName(event_type)) catch {};
        return;
    }
    const task_ctx = allocator.create(FireEventTaskContext) catch {
        // OOM: the outcome is lost; the request stays as it was, and no
        // event fires.
        owned.deinit(allocator);
        if (getInternal(instance)) |internal| internal.event_pending = false;
        releaseLoadHold(instance, runtime.SlabAllocator.generationOf(instance), generation);
        return;
    };
    task_ctx.* = .{
        .instance = instance,
        .instance_generation = runtime.SlabAllocator.generationOf(instance),
        .generation = generation,
        .outcome = owned,
        .allocator = allocator,
    };
    // HTML 4.8.4.3.5 "update the image data": "queue an element task on the
    // DOM manipulation task source given the img element" - named by its
    // node document's global (dom.element_tasks, [ruling queuetask1-3]).
    dom.element_tasks.queueElementTask(instance, .dom_manipulation, fireEventTaskCallback, task_ctx, dropImageEvent) catch dropImageEvent(task_ctx);
}

/// The response's body as the image request's image data: typed by MIME
/// Sniffing's rules for images ("the image sniffing rules ... with the
/// image's associated Content-Type headers giving the official type") and
/// decoded through the platform. The response's status is not consulted:
/// "whether the image is fetched successfully or not ... must be ignored
/// when determining the image's type and whether it is a valid image." A
/// network error, or no body, is no image.
///
/// The response is the unfiltered one (AsyncFetch delivers it with its type
/// set): an opaque response's body is still the image's - CORS-cross-origin
/// image data, which a canvas may draw but not read.
fn decodeResponse(response: *const fetch.internal.InternalResponse, element: *runtime.Instance) Outcome {
    const image = available_images.decodeResponse(response, element) orelse return .broken;
    return .{ .loaded = image };
}

/// The image request of one "update the image data", fetched in parallel
/// (fetch.algorithms.AsyncFetch, as a link's style sheet is). The loading
/// element's pending-activity hold lasts through its event; slab generations
/// still fence callbacks after forced document teardown.
///
/// Its response is decoded when the whole body has arrived (decodeResponse),
/// and the outcome applied in a task. The document's load event waits for the update
/// (InternalState.load_delay).
const ImageFetch = struct {
    allocator: std.mem.Allocator,
    element: *runtime.Instance,
    element_generation: u64,
    /// The load this fetch is for (InternalState.load_generation).
    load_generation: u64,
    realm: runtime.Context,
    fetch: ?*fetch.algorithms.AsyncFetch = null,

    fn client(self: *ImageFetch) fetch.algorithms.AsyncFetch.Client {
        return .{ .context = self, .done = done, .alive = alive, .gone = gone };
    }

    fn elementIsLive(self: *const ImageFetch) bool {
        return runtime.SlabAllocator.generationOf(self.element) == self.element_generation;
    }

    fn alive(context: *anyopaque) bool {
        const self: *ImageFetch = @ptrCast(@alignCast(context));
        return self.realm.hasEngine() and self.elementIsLive();
    }

    /// The element or its realm went with the fetch in flight; the fetch
    /// has been terminated, and no event fires.
    fn gone(context: *anyopaque) void {
        const self: *ImageFetch = @ptrCast(@alignCast(context));
        self.detach();
        self.allocator.destroy(self);
    }

    /// Take this fetch out of its element's state, by identity (DW-N2). The
    /// state is keyed by the element's address and never dereferences the
    /// element, and a state reissued at that address holds its own fetch -
    /// so no liveness gate: one cleared only while the element was live
    /// left a state whose slot a teardown had freed pointing at this fetch,
    /// which `gone` destroys, for that state's cancelFetch to destroy again.
    fn detach(self: *ImageFetch) void {
        self.fetch = null;
        if (Registry.get(self.element)) |internal| {
            if (internal.active_fetch == self) internal.active_fetch = null;
        }
    }

    /// The response, body and all: decoded into the image request's image
    /// data, or broken - applied, with load or error, in a task, unless a
    /// newer update superseded this one.
    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *ImageFetch = @ptrCast(@alignCast(context));
        self.detach();
        defer self.allocator.destroy(self);
        if (!self.elementIsLive()) {
            if (outcome) |result| {
                var r = result;
                r.deinit();
            } else |_| {}
            return;
        }
        const internal = getInternal(self.element) orelse return;
        const superseded = internal.load_generation != self.load_generation;
        var decoded: Outcome = blk: {
            var result = outcome catch break :blk .broken;
            defer result.deinit();
            if (superseded) break :blk .broken;
            break :blk decodeResponse(result.response, self.element);
        };
        if (superseded) {
            decoded.deinit(self.element.ctx.allocator);
            return;
        }
        internal.complete = true;
        queueImageTask(self.element, self.load_generation, decoded, self.element.ctx.allocator);
    }
};

/// HTML "update the image data" step 23's request: "create a potential-CORS
/// request given urlString, "image", and the current state of the element's
/// crossorigin content attribute"; its client the element's node
/// document's relevant settings object; its initiator type "img"; its
/// referrer policy the element's referrerpolicy attribute's state - then
/// fetched in parallel.
fn startImageFetch(instance: *runtime.Instance, url: []const u8, generation: u64, location: ?engine.ScriptLocation) !void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    internal.document = if (interfaces.Node.get_ownerDocument(instance) catch null) |document| same_object.Link.to(document) else null;
    const allocator = instance.ctx.allocator;
    const request = try fetch.internal.InternalRequest.init(allocator, url);
    var request_owned = true;
    defer if (request_owned) request.deinit();
    request.destination = .image;
    request.initiator_type = .img;
    // HTML update-the-image-data step 23: responsive image requests use
    // the imageset initiator (distinct from Resource Timing's "img").
    if (attributeValue(instance, "srcset") != null or pictureParent(instance) != null) request.initiator = .imageset;
    // "Create a potential-CORS request": mode "no-cors" for No CORS,
    // "cors" otherwise; credentials "include", or "same-origin" for
    // Anonymous; the use-URL-credentials flag set.
    const cors = attributeValue(instance, "crossorigin");
    if (cors) |state| {
        request.mode = .cors;
        request.credentials_mode = if (std.ascii.eqlIgnoreCase(state, "use-credentials")) .include else .same_origin;
    } else {
        request.mode = .no_cors;
        request.credentials_mode = .include;
    }
    request.use_url_credentials = true;
    request.referrer_policy = fetch.internal.policy_container.referrerPolicyFromAttribute(attributeValue(instance, "referrerpolicy"));
    // Where the script that started this update was (`queuingLocation`).
    if (location) |l| try request.setCspViolationLocation(.{ .url = l.url, .line = l.line, .column = l.column });
    // The client: the element's node document's relevant settings object -
    // that document's realm's global's, which is not the element's own realm
    // once the element was adopted into another realm's document before the
    // update's microtask ran (resource-timing/resource_reparenting.html: an
    // img made in a frame's document and moved to the parent is reported to
    // the parent's timeline, and one moved the other way to the frame's;
    // Chrome 157 and Firefox 160 pass 1/1 on the aligned runs at 2358bd4835).
    const client_realm = if (internal.document) |link| (if (link.isLive()) link.instance.ctx else instance.ctx) else instance.ctx;
    if (realmGlobal(client_realm)) |global| {
        var client = try @import("dom").global_settings.requestClient(global);
        defer client.deinit();
        try fetch.internal.populateRequestFromClient(request, client.request);
    }

    const image_fetch = try allocator.create(ImageFetch);
    errdefer allocator.destroy(image_fetch);
    image_fetch.* = .{
        .allocator = allocator,
        .element = instance,
        .element_generation = runtime.SlabAllocator.generationOf(instance),
        .load_generation = generation,
        .realm = instance.ctx,
    };
    // The fetch owns the request from here, even when it fails to start.
    request_owned = false;
    image_fetch.fetch = try fetch.algorithms.AsyncFetch.start(allocator, request, .{}, @import("dom").agent_fetches.of(instance.ctx), image_fetch.client());
    internal.active_fetch = image_fetch;
}

/// The value of `instance`'s attribute `name`, or null when it has none.
fn attributeValue(instance: *runtime.Instance, name: []const u8) ?[]const u8 {
    const value = (Element.call_getAttribute(instance, runtime.DOMString.initInterned(name)) catch return null) orelse return null;
    return value.asSlice();
}

/// The global of `realm`.
fn realmGlobal(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.getRealm() orelse return null;
    return @ptrCast(@alignCast(record.global_object orelse return null));
}

/// Task callback - fires load/error event on the element
/// This runs as a macrotask, after microtasks complete
fn fireEventTaskCallback(data: ?*anyopaque) void {
    const ctx: *FireEventTaskContext = @ptrCast(@alignCast(data.?));
    defer ctx.deinit();
    defer releaseLoadHold(ctx.instance, ctx.instance_generation, ctx.generation);

    const instance = ctx.instance;
    if (runtime.SlabAllocator.generationOf(instance) != ctx.instance_generation) return;
    const generation = ctx.generation;

    // Final generation check - don't fire if superseded
    const internal = getInternal(instance) orelse return;
    if (internal.load_generation != generation) {
        return; // Cancelled
    }
    internal.event_pending = false;
    // The outcome's steps, then the event.
    ctx.event_type = ctx.outcome.eventType();
    ctx.fire = applyOutcome(instance, internal, generation, &ctx.outcome);
    if (!ctx.fire) return;

    // The task runs from the event loop, not from script: it is run as a task
    // of the realm of the element's document, whose element task it is, which
    // enters it: not of the element's own, which may have gone with the frame
    // that it was made in (GitHub #1546). A realm that has gone (the page
    // navigated away) runs nothing, and the task has no one to report to: it
    // is dropped, as a task of a document that is not fully active is.
    engine.runTaskInRealm(dom.element_tasks.nodeDocumentRealm(instance), fireEventTaskSteps, ctx) catch {};
}
fn releaseLoadHold(instance: *runtime.Instance, instance_generation: u64, load_generation: u64) void {
    if (runtime.SlabAllocator.generationOf(instance) != instance_generation) return;
    const internal = getInternal(instance) orelse return;
    if (internal.load_generation == load_generation and internal.complete and !internal.event_pending) internal.releaseLoad(instance);
}
fn dropImageEvent(context: ?*anyopaque) void {
    const task: *FireEventTaskContext = @ptrCast(@alignCast(context.?));
    defer task.deinit();
    if (runtime.SlabAllocator.generationOf(task.instance) == task.instance_generation) if (getInternal(task.instance)) |internal| {
        if (internal.load_generation == task.generation) internal.event_pending = false;
    };
    releaseLoadHold(task.instance, task.instance_generation, task.generation);
}

/// The task's steps, inside the realm of the element's document: fire the event.
fn fireEventTaskSteps(data: ?*anyopaque) void {
    const ctx: *FireEventTaskContext = @ptrCast(@alignCast(data.?));
    fireEventOnElement(ctx.instance, @tagName(ctx.event_type)) catch {};
}

/// DOM "fire an event" named `event_type` at the element: an Event with its
/// type initialized, then dispatched. HTML's image loads fire load and error
/// without bubbles or cancelable ("fire an event named load at the img
/// element"). It is created in the realm of the element's document, as in
/// Chrome, where the text has the element's relevant realm, which may be that
/// of a frame that is gone.
///
/// The event is made by the constructor, which gives it its internal state
/// and its type: `Event.init` makes a bare instance that `initEvent` then
/// leaves untouched (it returns early on an event without state), so the
/// event this used to build had no type and reached no listener - no img
/// ever fired load or error.
fn fireEventOnElement(instance: *runtime.Instance, event_type: []const u8) !void {
    const event = try Event.call_constructor(
        dom.element_tasks.nodeDocumentRealm(instance),
        runtime.DOMString.initInterned(event_type),
        webidl.Opt(dictionaries.EventInit).passed(.{ .bubbles = false, .cancelable = false, .composed = false }),
    );
    // Not `defer deinit`: a listener can keep the event, and its wrapper then
    // owns it.
    const generation = runtime.SlabAllocator.generationOf(event);
    defer event.releaseIfUnwrapped(generation);

    // Fired by the user agent, so trusted (DOM 2.10). EventTarget is an
    // ancestor, so its impl (existing debt, unchanged).
    _ = try @import("dom").fire_event.dispatchTrusted(instance, event);
}

/// Setter for referrerPolicy
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try reflection.set(runtime.DOMString, instance, .{ .name = "referrerpolicy" }, value);
}

/// Setter for decoding
pub fn set_decoding(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try reflection.set(runtime.DOMString, instance, .{ .name = "decoding" }, value);
}

/// Setter for loading
pub fn set_loading(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try reflection.set(runtime.DOMString, instance, .{ .name = "loading" }, value);
}

/// Setter for fetchPriority
pub fn set_fetchPriority(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try reflection.set(runtime.DOMString, instance, .{ .name = "fetchpriority" }, value);
}

/// Operation: decode. HTML 4.8.4.1's decode() method steps.
///
/// The node document "stops being fully active": its destruction, and an
/// abort of it, end the update that the promises wait for, and reject them
/// (`discardRealm`, `abortDocument`).
pub fn call_decode(instance: *runtime.Instance) anyerror!runtime.JSValue {
    // 1. Let promise be a new promise.
    var promise = try engine.createPromise(instance.ctx);
    errdefer engine.releasePromiseCapability(&promise);
    engine.promiseAnswerComes(&promise);
    const result = try engine.retainValue(instance.ctx, promise.promiseValue().?);
    errdefer result.release();
    // 2. Queue a microtask - after update the image data's, which a src
    //    set just before queued.
    const allocator = instance.ctx.allocator;
    const waiting = try allocator.create(DecodeMicrotask);
    errdefer allocator.destroy(waiting);
    waiting.* = .{ .allocator = allocator, .element = same_object.Link.to(instance), .capability = promise };
    try engine.queueRealmMicrotask(instance.ctx, &DecodeMicrotask.steps, waiting);
    // 3. Return promise.
    return result.take();
}

/// decode() step 2's microtask.
const DecodeMicrotask = struct {
    allocator: std.mem.Allocator,
    element: same_object.Link,
    capability: engine.PromiseCapability,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = drop };

    fn run(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *DecodeMicrotask = @ptrCast(@alignCast(data.?));
        defer self.allocator.destroy(self);
        const instance = self.element.instance;
        const internal = if (self.element.isLive()) getOrCreateInternal(instance) catch null else null;
        const state = internal orelse {
            engine.releasePromiseCapability(&self.capability);
            return;
        };
        // 2.2. If the node document is not fully active, or the current
        //      request is broken, reject promise with an "EncodingError"
        //      DOMException. And so when there is no image and none is on
        //      its way - an img that never had a source - which HTML leaves
        //      waiting for good: Chrome 160, Firefox 162 and Safari 27.3
        //      reject it, and html/semantics/embedded-content/
        //      the-img-element/decode/image-decode.html asks for that.
        if (state.current.state == .broken or !nodeDocumentIsActive(instance) or state.hasNoneComing()) {
            rejectEncodingError(instance.ctx, &self.capability);
            return;
        }
        // 2.3. Otherwise, in parallel, wait for the current request to
        //      change, break or become completely available. Already
        //      completely available: decoded - resolved, or rejected when
        //      its decoding fails - in a task.
        state.decodes.append(state.allocator, .{ .capability = self.capability, .generation = state.current.generation }) catch {
            engine.releasePromiseCapability(&self.capability);
            return;
        };
        if (state.current.state == .completely_available) decodeCurrent(instance, state);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *DecodeMicrotask = @ptrCast(@alignCast(data.?));
        engine.releasePromiseCapability(&self.capability);
        self.allocator.destroy(self);
    }
};

fn nodeDocumentIsActive(instance: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return false;
    return dom.document_activity.activity(document, runtime.SlabAllocator.generationOf(document)) == .fully_active;
}

/// Reject `capability` with an "EncodingError" DOMException made in `realm`,
/// and release it.
fn rejectEncodingError(realm: runtime.Context, capability: *engine.PromiseCapability) void {
    defer engine.releasePromiseCapability(capability);
    const exception = engine.createDOMException(realm, "EncodingError", "The image cannot be decoded.") catch return;
    defer exception.release();
    engine.rejectPromise(capability, exception.value) catch {};
}

const Settlement = enum {
    /// The current request changed or broke: every waiting promise rejects.
    reject_all,
    /// The current request became completely available and its image
    /// decodes: the promises waiting on it resolve.
    resolve_current,
    /// The current request became completely available but its decoding
    /// fails (DecodedImage.decodingFails): the promises waiting on it
    /// reject.
    reject_current,

    /// The settlement of the promises waiting on a completely available
    /// current request whose `image` needs no more decoding: "If decoding
    /// does not need to be performed for this image (for example because
    /// it is a vector graphic) or the decoding process completes
    /// successfully" - resolved; "If decoding fails" - rejected.
    fn ofDecoded(image: DecodedImage) Settlement {
        if (image.vector) return .resolve_current;
        return if (image.decodingFails()) .reject_current else .resolve_current;
    }
};

/// decode() step 2.3, for a current request that is completely available:
/// "Decode the image", then settle the promises waiting on it
/// [ruling imgdecode1-1].
///
/// An SVG needs no decoding: its promises resolve. HTML: "If decoding does
/// not need to be performed for this image (for example because it is a
/// vector graphic) ... resolve promise with undefined"; Blink's
/// ImageLoader::DispatchDecodeRequestsIfComplete and WebKit's
/// ImageLoader::decode ("if (!bitmapImage) ... resolveDecodePromises()")
/// resolve a non-bitmap image without decoding it. Pixels already decoded
/// (a canvas drew the image, or an earlier decode) settle as they are.
/// Otherwise the decode runs "in parallel", on the Browser's image decode
/// thread (dom.image_decodes) - Blink's ChromeClient::RequestDecode, Gecko's
/// DecodePool, WebKit's BitmapImage::decode - and its answer settles the
/// promises (`answerDecode`). With no loop to answer on (a context built
/// for tests) or no thread to run it, it decodes here.
fn decodeCurrent(instance: *runtime.Instance, internal: *InternalState) void {
    const generation = internal.current.generation;
    const waiting = for (internal.decodes.items) |decode| {
        if (decode.generation == generation) break true;
    } else false;
    if (!waiting) return;
    const image = internal.current.image orelse return settleDecodes(instance, internal, .reject_current);
    if (!image.needsDecoding()) return settleDecodes(instance, internal, Settlement.ofDecoded(image));
    // A decode for this request is already running: its answer settles
    // every promise waiting on the request.
    if (internal.decode_job) |job| if (job.request_generation == generation) return;
    if (startDecodeJob(instance, internal, image)) return;
    _ = image.decodeNow(runtime.BrowserScope.ofInstance(instance));
    settleDecodes(instance, internal, Settlement.ofDecoded(image));
}

/// Ask the Browser's image decode thread to decode `image` for the current
/// request. False when it cannot be asked: no loop to answer on, no memory,
/// no thread.
fn startDecodeJob(instance: *runtime.Instance, internal: *InternalState, image: DecodedImage) bool {
    const sink = instance.ctx.task_sink orelse return false;
    if (instance.ctx.getOptionalEventLoop() == null) return false;
    const encoded = image.encoded orelse return false;
    const decodes = image_decodes.of(runtime.BrowserScope.ofInstance(instance)) orelse return false;
    // Any job for an older request is moot.
    internal.endDecodeJob(instance);
    const job = image_decodes.Job.create(image.allocator, .{
        .encoded = encoded,
        .pixel_bytes = @as(usize, image.width) * image.height * 4,
        .sink = sink,
        // decode() step 1's global: "this's relevant global object",
        // captured here, on the element's thread.
        .global = runtime.global_tasks.crossThreadGlobal(instance),
        .owner = instance,
        .owner_generation = runtime.SlabAllocator.generationOf(instance),
        .request_generation = internal.current.generation,
        .answer = answerDecode,
    }) catch return false;
    // The asker's reference: kept until the answer runs or the request
    // changes. The other is the thread's, which `post` takes whatever
    // happens.
    internal.decode_job = job;
    internal.keepDecode(instance);
    if (decodes.post(job)) return true;
    internal.endDecodeJob(instance);
    return false;
}

/// The decode thread's answer, as a global task of the img's relevant
/// global on the DOM manipulation task source: on the element's thread.
/// When it still answers the element's current request, the pixels become
/// the image's and the promises waiting on the request settle - here: this
/// task is decode() step 2.3's queued global task. A request that changed
/// or went meanwhile canceled the job (`endDecodeJob`); its pixels are
/// freed.
fn answerDecode(job: *image_decodes.Job) void {
    const outcome = job.takeResult();
    var adopted = false;
    defer if (!adopted) if (outcome) |result| if (result) |image| image.free(job.allocator) else |_| {};
    const instance: *runtime.Instance = @ptrCast(@alignCast(job.owner));
    if (runtime.SlabAllocator.generationOf(instance) != job.owner_generation) return;
    const internal = getInternal(instance) orelse return;
    if (internal.decode_job != job) return;
    internal.endDecodeJob(instance);
    if (internal.current.generation != job.request_generation) return;
    const image = internal.current.image orelse return;
    const result = outcome orelse return;
    const scope = runtime.BrowserScope.ofInstance(instance);
    if (image.encoded == job.encoded) {
        // The job decoded this image's own bytes, with its allocator.
        adopted = true;
        image.install(available_images.Pixels.of(scope), result);
    } else if (image.needsDecoding()) {
        _ = image.decodeNow(scope);
    }
    settleNow(instance, internal, Settlement.ofDecoded(image));
}

/// Settle the promises `settlement` ends in this task (the caller is the
/// global task that settles them), as `settleDecodes` queues them.
fn settleNow(instance: *runtime.Instance, internal: *InternalState, settlement: Settlement) void {
    const task = takeSettled(instance, internal, settlement) orelse return;
    DecodeTask.run(task);
}

/// End the decode() promises `settlement` ends: "queue a global task on the
/// DOM manipulation task source" to resolve or reject them.
fn settleDecodes(instance: *runtime.Instance, internal: *InternalState, settlement: Settlement) void {
    // The current request changed or broke: a decode running for it is
    // moot (lesson architecture-moving-a-step-to-another-thread-turns-a-
    // same-task-cancel-into-a-race: every cancel of the request reaches the
    // job, and a late answer finds it canceled).
    if (settlement == .reject_all) internal.endDecodeJob(instance);
    const task = takeSettled(instance, internal, settlement) orelse return;
    // HTML 4.8.3 img decode() steps: "queue a global task on the DOM manipulation
    // task source with global" - step 1's "this's relevant global object",
    // the img's own realm's - an answer, which a removed frame's gets too
    // (runtime.global_tasks). No loop (a context built for tests): the steps
    // run now.
    runtime.global_tasks.queueAnswer(instance.ctx, .dom_manipulation, DecodeTask.run, task, DecodeTask.drop) catch DecodeTask.run(task);
}

/// The promises `settlement` ends, taken from the element's list into a
/// task that settles them; null when none does.
fn takeSettled(instance: *runtime.Instance, internal: *InternalState, settlement: Settlement) ?*DecodeTask {
    if (internal.decodes.items.len == 0) return null;
    var taken: std.ArrayList(engine.PromiseCapability) = .empty;
    var i: usize = 0;
    while (i < internal.decodes.items.len) {
        const waiting = internal.decodes.items[i];
        const ends = switch (settlement) {
            .reject_all => true,
            .resolve_current, .reject_current => waiting.generation == internal.current.generation,
        };
        if (!ends) {
            i += 1;
            continue;
        }
        taken.append(internal.allocator, waiting.capability) catch {
            i += 1;
            continue;
        };
        _ = internal.decodes.orderedRemove(i);
    }
    if (taken.items.len == 0) return null;
    const task = internal.allocator.create(DecodeTask) catch {
        for (taken.items) |*capability| engine.releasePromiseCapability(capability);
        taken.deinit(internal.allocator);
        return null;
    };
    task.* = .{ .allocator = internal.allocator, .realm = instance.ctx, .capabilities = taken, .resolve = settlement == .resolve_current };
    return task;
}

/// The global task that settles decode() promises.
const DecodeTask = struct {
    allocator: std.mem.Allocator,
    realm: runtime.Context,
    capabilities: std.ArrayList(engine.PromiseCapability),
    resolve: bool,

    fn run(data: ?*anyopaque) void {
        const self: *DecodeTask = @ptrCast(@alignCast(data.?));
        defer self.deinit();
        _ = runtime.global_tasks.answerInRealm(self.realm, steps, self);
    }

    fn steps(data: ?*anyopaque) void {
        const self: *DecodeTask = @ptrCast(@alignCast(data.?));
        for (self.capabilities.items) |*capability| {
            if (self.resolve) {
                engine.resolvePromise(capability, .undefined) catch {};
                engine.releasePromiseCapability(capability);
            } else {
                rejectEncodingError(self.realm, capability);
            }
        }
        self.capabilities.clearRetainingCapacity();
    }

    fn drop(data: ?*anyopaque) void {
        const self: *DecodeTask = @ptrCast(@alignCast(data.?));
        self.deinit();
    }

    fn deinit(self: *DecodeTask) void {
        for (self.capabilities.items) |*capability| engine.releasePromiseCapability(capability);
        self.capabilities.deinit(self.allocator);
        self.allocator.destroy(self);
    }
};
