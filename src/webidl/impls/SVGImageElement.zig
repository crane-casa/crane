//! Implementation for SVGImageElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const SVGImageElement = interfaces.SVGImageElement;
const dom = @import("dom");
const same_object = dom.same_object;
const engine = @import("engine");
const images = dom.style.engine.available_images;
const resources = dom.style.engine.resource_loading.svg_resources;

pub const State = SVGImageElement.State;

pub const ImplError = error{
    NotImplemented,
};

pub const InternalState = struct {
    /// The SVG image element's insertion steps, dispatched by kind
    /// (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{ .insertion = &insertionSteps, .adopting = &adoptingSteps };

    loader: ?*images.Loader = null,
    /// A fetch queued for the next microtask checkpoint (`queueUpdate`) that
    /// has not run: until it runs it holds a keep of the element and a delay
    /// of its node document's load event.
    queued: ?Queued = null,
    allocator: std.mem.Allocator,
    /// The promises of decode() that wait for the picture that is asked for.
    decodes: std.ArrayList(engine.PromiseCapability) = .empty,
    /// How often another picture was asked for: a decode() is for the one that was when it was called.
    revision: u32 = 0,

    pub fn deinit(self: *InternalState) void {
        for (self.decodes.items) |*capability| engine.releasePromiseCapability(capability);
        self.decodes.deinit(self.allocator);
        self.decodes = .empty;
        // The element goes - its realm is ending, since a queued update keeps
        // it otherwise: the microtask will find it gone, the keep goes with the
        // realm, and the load delay ends here.
        if (self.queued) |queued| {
            self.queued = null;
            queued.endDelay();
        }
        const loader = self.loader;
        self.loader = null;
        if (loader) |value| value.destroy();
    }
};

/// What a queued update holds of the element's node document: a delay of its
/// load event, ended once the update has run (the fetch it starts delays the
/// event itself) or the element has gone.
const Queued = struct {
    document: *runtime.Instance,
    document_generation: u64,
    document_realm: runtime.Context,

    fn of(document: *runtime.Instance) Queued {
        return .{ .document = document, .document_generation = runtime.SlabAllocator.generationOf(document), .document_realm = document.ctx };
    }

    fn endDelay(self: Queued) void {
        // Realm first: its teardown may already have freed the slab ledger.
        if (!self.document_realm.hasEngine()) return;
        if (runtime.SlabAllocator.generationOf(self.document) != self.document_generation) return;
        dom.document_lifecycle.undelayLoadEvent(self.document);
    }
};
const Registry = runtime.InstanceRegistry(.svg_image_element, InternalState);

pub fn installHooks() void {
    resources.installAttributeSteps();
    dom.image_sources.installSvgImageElement(pictureOf, usabilityOf);
    dom.style.hooks.install(.{ .svg_image_resource_changed = resourceChanged });
    dom.orphan_states.installRegistrySweep(Registry);
    dom.document_fetches.install(.{ .discard = discardRealm, .prepare_abort = prepareAbort, .abort = abortDocument });
}

/// The element's picture: `width` and `height` are of it where they are `auto`.
fn pictureOf(instance: *runtime.Instance) ?*const dom.style.engine.available_images.Image {
    const internal = Registry.get(instance) orelse return null;
    return (internal.loader orelse return null).image;
}

/// HTML "check the usability of the image argument" for an SVG image element: one whose image could not be had is broken, and one whose image has not come draws nothing.
fn usabilityOf(instance: *runtime.Instance, space: dom.canvas_colors.Space, when: dom.image_sources.When) dom.image_sources.Usability {
    const internal = Registry.get(instance) orelse return .bad;
    const loader = internal.loader orelse return .bad;
    const image = loader.image orelse return if (loader.answered) .invalid_state else .bad;
    if (image.width == 0 or image.height == 0) return .bad;
    return dom.image_sources.usabilityOf(image, runtime.BrowserScope.ofInstance(instance), space, when);
}

/// The generated SVGGraphicsElement construction/destruction chain owns
/// the ancestors. This registry owns only this element's resource state.
pub fn initOwn(instance: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = StateType;
    _ = args;
    const internal = try Registry.createIn(instance, runtime.arenaOf(instance));
    internal.* = .{ .allocator = instance.ctx.allocator };
    instance.getState(State).own._internal = internal;
}

pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Registry.get(instance)) |internal| internal.deinit();
    if (instance.stateAs(State)) |state| state.own._internal = null;
    Registry.remove(instance);
}

/// Another address, or another way to ask for it: who waits for the picture before is told that it does not come, and the next one is loaded.
fn resourceChanged(instance: *runtime.Instance) void {
    if (Registry.get(instance)) |internal| {
        internal.revision +%= 1;
        settleDecodes(instance, internal, .rejected);
    }
    queueUpdate(instance);
}

/// SVG 2 §§12.3, 16.1.7: an href change loads the image, whether or not it
/// is displayed - and so does a crossorigin change, an insertion and an
/// adoption. SVG 2 does not say WHEN the fetch starts. Crane starts it as
/// HTML's img "update the image data" does (step 8: queue a microtask;
/// HTMLImageElement startLoad), and as Chrome and Firefox start an SVG
/// image's: in a microtask queued at the change, with the attributes and the
/// node document the element has when the microtask runs. So href,
/// crossorigin and insertion in one task make ONE request, with their final
/// values. Blink: SVGImageElement's href and crossorigin changes call
/// ImageLoader::UpdateFromElement, which queues a microtask unless
/// ShouldLoadImmediately - an image its memory cache holds, or an object,
/// embed or video element (third_party/blink/renderer/core/loader/
/// image_loader.cc, read 2026-11-20). WebKit fetches at once
/// (SVGImageElement::attributeChanged -> ImageLoader::updateFromElement).
/// wpt.fyi a3830cd8f7, fetch/metadata/generated/svg-image.https.sub.html's
/// three crossorigin subtests (href set, then crossorigin): Chrome 158 and
/// Firefox 160 pass all three, Safari 27.2 fails two - golden rule 2, the
/// majority. Crane fetched at once too and failed all three: the first,
/// no-cors request was recorded, the second got the stash's refusal (lane
/// flk2). Until the microtask runs the element is kept and its document's
/// load event delayed, as img's are from its update's start.
fn queueUpdate(instance: *runtime.Instance) void {
    const internal = Registry.get(instance) orelse return;
    // One queued update reads the element as it is when it runs.
    if (internal.queued != null) return;
    // No event loop (a document no Browser runs) or no document: at once.
    const loop = instance.ctx.getOptionalEventLoop() orelse return updateNow(instance);
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return updateNow(instance);
    const allocator = instance.ctx.allocator;
    const context = allocator.create(UpdateMicrotask) catch return updateNow(instance);
    context.* = .{
        .instance = instance,
        .instance_generation = runtime.SlabAllocator.generationOf(instance),
        .realm = instance.ctx,
        .allocator = allocator,
    };
    // A keep the engine could not record: at once, as with no memory for
    // the microtask (lane traceerr1).
    engine.keepPlatformObjectAliveChecked(instance) catch {
        allocator.destroy(context);
        return updateNow(instance);
    };
    internal.queued = Queued.of(document);
    dom.document_lifecycle.delayLoadEvent(document);
    // On the element's window agent's queue (Microtask.realm): a host's DOM
    // edit or the parser queues it outside any script (lane bfh1).
    loop.queueMicrotask(.{ .callback = UpdateMicrotask.run, .context = context, .drop = UpdateMicrotask.dropped, .realm = instance.ctx });
}

/// A queued update's microtask: the element, checked by slab generation.
const UpdateMicrotask = struct {
    instance: *runtime.Instance,
    instance_generation: u64,
    realm: runtime.Context,
    allocator: std.mem.Allocator,

    fn run(data: ?*anyopaque) void {
        finish(@ptrCast(@alignCast(data.?)), true);
    }

    /// It will never run (Microtask.drop): no fetch, and what it held goes.
    fn dropped(data: ?*anyopaque) void {
        finish(@ptrCast(@alignCast(data.?)), false);
    }

    fn finish(self: *UpdateMicrotask, update: bool) void {
        const instance = self.instance;
        const instance_generation = self.instance_generation;
        const realm = self.realm;
        self.allocator.destroy(self);
        // Realm first: its teardown may already have freed the slab ledger.
        if (!realm.hasEngine()) return;
        if (runtime.SlabAllocator.generationOf(instance) != instance_generation) return;
        const internal = Registry.get(instance) orelse return;
        const queued = internal.queued orelse return;
        internal.queued = null;
        if (update) updateNow(instance);
        // The fetch, if any, took its own keep and delay first.
        queued.endDelay();
        engine.releasePlatformObject(instance);
    }
};

/// The update itself, against the element's attributes now: the image's
/// fetch, superseding the one in flight, or its cancellation.
fn updateNow(instance: *runtime.Instance) void {
    const internal = Registry.get(instance) orelse return;
    const source = resources.href(instance) orelse {
        // Without an address it has no picture either.
        if (internal.loader) |loader| {
            _ = loader.forget();
            loader.answered = false;
        }
        return settleDecodes(instance, internal, .rejected);
    };
    if (internal.loader == null) internal.loader = images.Loader.create(instance) catch return;
    const data = dom.element_data.of(instance) orelse return;
    const cors = if (data.findAttribute(null, "crossorigin")) |attribute| attribute.value else null;
    internal.loader.?.start(source, .{
        .initiator = .image,
        .cors = images.CorsSetting.fromAttribute(cors),
        .invalid_source = .queue_error,
        .changed = &pictureAnswered,
    }) catch {};
    // Nothing is asked for in a document that nobody shows.
    if (Registry.get(instance)) |now| if (now.loader) |loader| if (!loader.pending and !loader.answered) settleDecodes(instance, now, .rejected);
}

/// decode(), which SVG 2 does not have (specs/supplementary/svg-image-decode.idl; docs/deviations.md; GitHub #1466): HTML 4.8.4.1's method steps, for the picture that `href` names.
pub fn call_decode(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const internal = Registry.get(instance) orelse return error.InvalidStateError;
    // 1. "Let promise be a new promise."
    var promise = try engine.createPromise(instance.ctx);
    errdefer engine.releasePromiseCapability(&promise);
    engine.promiseAnswerComes(&promise);
    const result = try engine.retainValue(instance.ctx, promise.promiseValue().?);
    errdefer result.release();
    // 2. "Queue a microtask", behind the one that asks for the picture (`queueUpdate`).
    const allocator = instance.ctx.allocator;
    const waiting = try allocator.create(DecodeMicrotask);
    errdefer allocator.destroy(waiting);
    waiting.* = .{ .allocator = allocator, .element = .to(instance), .revision = internal.revision, .capability = promise };
    try engine.queueRealmMicrotask(instance.ctx, &DecodeMicrotask.steps, waiting);
    // 3. "Return promise."
    return result.take();
}

/// Step 2's microtask.
const DecodeMicrotask = struct {
    allocator: std.mem.Allocator,
    element: same_object.Link,
    revision: u32,
    capability: engine.PromiseCapability,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = run, .dropped = drop };

    fn run(data: ?*anyopaque, _: runtime.JSValue) void {
        const self: *DecodeMicrotask = @ptrCast(@alignCast(data.?));
        defer self.allocator.destroy(self);
        const instance = self.element.instance;
        const internal = (if (self.element.isLive()) Registry.get(instance) else null) orelse return engine.releasePromiseCapability(&self.capability);
        // 2.3: it waits for the picture.
        internal.decodes.append(internal.allocator, self.capability) catch return engine.releasePromiseCapability(&self.capability);
        // 2.2: "If this's node document is not fully active, or this's current request's state is broken, then reject promise with an "EncodingError" DOMException." So too where another
        // picture was asked for since, and where none is.
        const waits = internal.queued != null or if (internal.loader) |loader| loader.pending and !loader.answered else false;
        const is_there = if (internal.loader) |loader| loader.answered else false;
        if (internal.revision != self.revision or !isInActiveDocument(instance)) {
            const last = internal.decodes.items.len - 1;
            var one: [1]engine.PromiseCapability = .{internal.decodes.items[last]};
            internal.decodes.items.len = last;
            settle(instance, &one, .rejected);
        } else if (!waits) if (is_there) pictureAnswered(instance) else settleDecodes(instance, internal, .rejected);
    }

    fn drop(data: ?*anyopaque) void {
        const self: *DecodeMicrotask = @ptrCast(@alignCast(data.?));
        engine.releasePromiseCapability(&self.capability);
        self.allocator.destroy(self);
    }
};

fn isInActiveDocument(instance: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return false;
    return dom.document_activity.activity(document, runtime.SlabAllocator.generationOf(document)) == .fully_active;
}

/// The picture that is asked for is there, or does not come: step 2.3 "decode the image", and the answer. It is decoded here where nobody has drawn it yet.
fn pictureAnswered(instance: *runtime.Instance) void {
    const internal = Registry.get(instance) orelse return;
    if (internal.decodes.items.len == 0) return;
    const loader = internal.loader orelse return settleDecodes(instance, internal, .rejected);
    const image = (if (loader.answered) loader.image else null) orelse return settleDecodes(instance, internal, .rejected);
    // ("If decoding does not need to be performed for this image (for example because it is a vector graphic)".)
    if (image.needsDecoding()) _ = image.decodeNow(runtime.BrowserScope.ofInstance(instance));
    settleDecodes(instance, internal, if (!image.vector and image.decodingFails()) .rejected else .resolved);
}

const Answer = enum { resolved, rejected };

fn settleDecodes(instance: *runtime.Instance, internal: *InternalState, answer: Answer) void {
    if (internal.decodes.items.len == 0) return;
    var waiting = internal.decodes;
    internal.decodes = .empty;
    defer waiting.deinit(internal.allocator);
    settle(instance, waiting.items, answer);
}

fn settle(instance: *runtime.Instance, capabilities: []engine.PromiseCapability, answer: Answer) void {
    const Steps = struct {
        realm: runtime.Context,
        capabilities: []engine.PromiseCapability,
        answer: Answer,

        fn run(data: ?*anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(data.?));
            for (self.capabilities) |*capability| switch (self.answer) {
                .resolved => engine.resolvePromise(capability, .undefined) catch {},
                .rejected => {
                    const exception = engine.createDOMException(self.realm, "EncodingError", "The image cannot be decoded.") catch continue;
                    defer exception.release();
                    engine.rejectPromise(capability, exception.value) catch {};
                },
            };
        }
    };
    var steps: Steps = .{ .realm = instance.ctx, .capabilities = capabilities, .answer = answer };
    _ = runtime.global_tasks.answerInRealm(instance.ctx, Steps.run, &steps);
    for (capabilities) |*capability| engine.releasePromiseCapability(capability);
}

fn insertionSteps(node: *dom.NodeBase) bool {
    if (node.node_type != dom.NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return false));
    const internal = Registry.get(instance) orelse return false;
    // An href set while detached may already have started, or be queued.
    // Insertion must not duplicate it; an inert document's attempt has no
    // document owner.
    if (internal.loader) |loader| if (loader.document != null) return false;
    queueUpdate(instance);
    return true;
}

fn adoptingSteps(instance: *runtime.Instance, _: ?*runtime.Instance) void {
    const internal = Registry.get(instance) orelse return;
    if (internal.loader) |loader| loader.cancel();
    // A queued update fetches for the new document: its load event is the
    // one delayed now.
    if (internal.queued) |queued| {
        const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return;
        queued.endDelay();
        internal.queued = Queued.of(document);
        dom.document_lifecycle.delayLoadEvent(document);
        return;
    }
    queueUpdate(instance);
}

fn discardRealm(realm: runtime.Context) void {
    var iterator = Registry.iterator(realm.browserScope() orelse return) orelse return;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| {
        if (loader.realm == realm) loader.cancel();
    };
}

fn prepareAbort(document: *runtime.Instance) bool {
    var iterator = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return false;
    var marked = false;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| {
        marked = loader.markAbort(document) or marked;
    };
    return marked;
}

fn abortDocument(document: *runtime.Instance) void {
    var iterator = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| loader.abortMarked(document);
}

/// SVG 2 embedded.html 12.3.6: x reflects the x attribute, an SVGAnimatedLength (SVG 2 types.html
/// 4.6; dom.svg_reflection.lengths_of.x), one object per element kept by the generated [SameObject]
/// cache.
pub fn get_x(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedLength.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.lengths_of.x,
    });
}

/// SVG 2 embedded.html 12.3.6: y reflects the y attribute, an SVGAnimatedLength (SVG 2 types.html
/// 4.6; dom.svg_reflection.lengths_of.y), one object per element kept by the generated [SameObject]
/// cache.
pub fn get_y(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedLength.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.lengths_of.y,
    });
}

/// SVG 2 embedded.html 12.3.6: width reflects the width attribute, an SVGAnimatedLength (SVG 2 types.html
/// 4.6; dom.svg_reflection.lengths_of.width), one object per element kept by the generated [SameObject]
/// cache.
pub fn get_width(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedLength.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.lengths_of.width,
    });
}

/// SVG 2 embedded.html 12.3.6: height reflects the height attribute, an SVGAnimatedLength (SVG 2 types.html
/// 4.6; dom.svg_reflection.lengths_of.height), one object per element kept by the generated [SameObject]
/// cache.
pub fn get_height(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedLength.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
        .reflected = &dom.svg_reflection.lengths_of.height,
    });
}

/// SVG 2 embedded.html: preserveAspectRatio reflects the preserveAspectRatio attribute, an
/// SVGAnimatedPreserveAspectRatio (coords.html 8.15.5) made per call and
/// kept by the generated [SameObject] cache.
pub fn get_preserveAspectRatio(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.SVGAnimatedPreserveAspectRatio.initWith(instance.ctx.allocator, instance.ctx, .{
        .reflected_element = instance,
    });
}

/// Getter for crossOrigin
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const data = dom.element_data.of(instance) orelse return null;
    const attribute = data.findAttribute(null, "crossorigin") orelse return null;
    return runtime.DOMString.initInterned(if (images.CorsSetting.fromAttribute(attribute.value) == .use_credentials) "use-credentials" else "anonymous");
}

/// Setter for crossOrigin
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |text| try dom.element_attributes.set(instance, "crossorigin", text.asSlice(), .{}) else dom.element_attributes.remove(instance, null, "crossorigin");
}

/// Getter for referrerPolicy: SVG 2 12.5.1 "Interface SVGImageElement", "The referrerPolicy IDL
/// attribute reflects the 'referrerpolicy' content attribute, limited to
/// only known values" - HTML 2.6.1's enumerated reflection over the
/// referrer policies (Referrer Policy 3), the empty string for a missing or
/// invalid value, as HTMLImageElement's and HTMLScriptElement's.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "referrerpolicy",
        .keywords = dom.reflection.referrer_policy_keywords,
    });
}

/// Setter for referrerPolicy: sets the content attribute to the value as
/// given (HTML 2.6.1, the DOMString setter steps).
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try dom.reflection.set(runtime.DOMString, instance, .{ .name = "referrerpolicy" }, value);
}
