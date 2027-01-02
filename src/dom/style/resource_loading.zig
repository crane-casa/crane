//! Resources named by used style values (CSS Values 4 §4.5.4).
//!
//! A document owns its cache in StyleEngine.Rare. Entries own request
//! metadata, never elements or computed styles. They survive style changes
//! so equivalent pending and completed requests are reused. The document's
//! teardown cancels every outstanding fetch before freeing its entries.

const std = @import("std");
const dropping = @import("dropping");
const builtin = @import("builtin");
const invariant = @import("invariant");
const Allocator = std.mem.Allocator;
const ResourceSelection = @import("engine.zig").ResourceSelection;
const runtime = @import("runtime");
const fetch = @import("fetch");
const interfaces = @import("interfaces");
const css = @import("css");
const platform = @import("platform");
const hooks = @import("hooks.zig");
const StyleEngine = @import("engine.zig").StyleEngine;
const document_activity = @import("../document_activity.zig");
const instance_bridge = @import("../instance_bridge.zig");
const element_data = @import("../element_data.zig");
const attribute_names = @import("../attribute_names.zig");
const details_contents = @import("../details_contents.zig");
const NodeBase = @import("../node_base.zig").NodeBase;
const layout_source = @import("../layout_source.zig");
const available_images = @import("available_images.zig");
pub const font_loading = @import("font_loading.zig");
pub const svg_resources = @import("svg_resources.zig");
const animated_resources = @import("animated_resources.zig");

/// Synchronous parse context. The URL resolver points into THIS value only
/// after options() is called on the caller's stable local variable. Parsed
/// URL values retain the immutable source; neither it nor a parsed value
/// retains the element used to resolve the URL.
pub const ParseContext = struct {
    parse: css.properties.ParseOptions,
    source: ?*css.style_values.ResourceSource = null,
    namespaces: ?*css.namespace_map.NamespaceMap = null,
    url_context: ?@import("sheet.zig").UrlContext = null,
    /// What was seen of the text, for its parse.
    look: ?css.value_text.Look = null,

    pub fn options(self: *const ParseContext) css.properties.ParseOptions {
        var result = self.parse;
        if (self.look) |*look| result.look = look;
        result.resource_source = self.source;
        result.namespaces = self.namespaces;
        if (self.url_context) |*context| result.url_resolver = context.resolver();
        return result;
    }

    pub fn deinit(self: *ParseContext) void {
        if (self.source) |source| source.unref();
        self.source = null;
        if (self.namespaces) |map| map.release();
        self.namespaces = null;
    }

    pub fn forSheet(record: *@import("sheet.zig").SheetRecord, instance: *runtime.Instance, text: []const u8) Allocator.Error!ParseContext {
        const map = try record.namespaceMap(instance);
        // Acquire the fallible source before taking the additional map hold.
        const source = try record.resourceSource(text);
        if (map) |m| m.retain();
        return .{
            .parse = .{ .allocator = record.allocator, .quirks = record.mode.quirks },
            .source = source,
            .namespaces = map,
            .url_context = record.urlContext(instance),
        };
    }
};

/// CSS Values 4 §4.5.1: an inline URL's base is its element's node-document
/// base, captured at parse time. Its fetch referrer/policy use the client.
/// No source or base string is allocated for resource-free text (Q25).
pub fn inlineParseContext(element: *runtime.Instance, allocator: Allocator, quirks: bool, text: []const u8) Allocator.Error!ParseContext {
    var result: ParseContext = .{ .parse = .{ .allocator = allocator, .quirks = quirks }, .look = .at(text) };
    if (!lookMayHaveResources(&result.look.?)) return result;
    // `baseURI`, borrowed: the source has a copy. What script gives as a text outside any element - a FontFace's source, a
    // registered property's initial value, CSSStyleValue.parse() - comes with the document itself, whose node document is
    // null in its own state.
    const document = @import("../encoding_parse.zig").nodeDocumentOf(element);
    const base = if (document) |known| @import("../document_internals.zig").documentBaseURL(known) orelse "" else "";
    const engine = if (document) |known| hooks.engineOf(known) else null;
    const source = if (engine) |its| try its.inlineSource(allocator, base) else try css.style_values.ResourceSource.create(allocator, .{ .base_url = base });
    result.source = source;
    result.url_context = .{ .instance = element, .base = source.base_url };
    return result;
}

/// `inlineParseContext` of a text that script gives in a worker, which has no
/// document: `owner` is the object made of it. Its base is the API base URL of
/// the settings object, the worker's own URL (HTML 10.2.3), and its addresses
/// are in UTF-8, as every one of a worker's.
pub fn workerParseContext(owner: *runtime.Instance, allocator: Allocator, text: []const u8) Allocator.Error!ParseContext {
    var result: ParseContext = .{ .parse = .{ .allocator = allocator }, .look = .at(text) };
    if (!lookMayHaveResources(&result.look.?)) return result;
    const source = try css.style_values.ResourceSource.create(allocator, .{ .base_url = owner.ctx.documentUrl() orelse "" });
    result.source = source;
    result.url_context = .{ .instance = owner, .base = source.base_url };
    return result;
}

/// HTML rendering §15.3.4 / §15.3.9: precisely these local names have a
/// background presentational hint. Called once before the existing selector
/// attribute scan, so all other elements pay only this bounded name lookup.
pub fn hasBackgroundHint(local_name: []const u8) bool {
    const names = std.StaticStringMap(void).initComptime(.{
        .{ "body", {} },  .{ "table", {} }, .{ "thead", {} }, .{ "tbody", {} },
        .{ "tfoot", {} }, .{ "tr", {} },    .{ "td", {} },    .{ "th", {} },
    });
    return names.has(local_name);
}

fn isBackgroundHintElement(element: *runtime.Instance) bool {
    const data = element_data.of(element) orelse return false;
    return hasBackgroundHint(data.localName()) and
        std.mem.eql(u8, data.namespaceSlice() orelse "", "http://www.w3.org/1999/xhtml");
}

/// The caller already checked the tag and found the attribute during its
/// existing scan. An absent attribute returns without parsing/allocation.
/// The cache owns a copy; no attribute slice survives this synchronous call.
pub fn backgroundHint(element: *runtime.Instance, state: *@import("element_style.zig").ElementStyle, attribute: ?[]const u8) Allocator.Error!?*const css.declarations.DeclarationBlock {
    const input = attribute orelse {
        state.dropBackgroundHint();
        return null;
    };
    if (input.len == 0) {
        state.dropBackgroundHint();
        return null;
    }
    const base = interfaces.Node.get_baseURI(element) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => "",
    };
    defer if (base.len != 0) element.ctx.allocator.free(base);
    // DOM mutations invalidate computed style; checking the captured base
    // here also invalidates the hint after base[href] changes, while an
    // unrelated mutation reuses the already parsed/resolved value.
    if (state.backgroundHint()) |old| {
        if (std.mem.eql(u8, old.input, input) and std.mem.eql(u8, old.source.base_url, base)) return &old.block;
    }
    const allocator = state.allocator;
    const hint = try allocator.create(@import("element_style.zig").BackgroundHint);
    errdefer allocator.destroy(hint);
    const owned_input = try allocator.dupe(u8, input);
    errdefer allocator.free(owned_input);
    const source = try css.style_values.ResourceSource.create(allocator, .{ .base_url = base });
    errdefer source.unref();
    var block = css.declarations.DeclarationBlock.init(allocator);
    errdefer block.deinit();
    // HTML's hint algorithm: encoding-parse-and-serialize against the node
    // document, then supply that absolute URL to the normal typed grammar.
    // The latter gets NO resolver: a URL is resolved only once.
    if (try @import("../encoding_parse.zig").encodingParseAndSerialize(element, input)) |url| {
        defer element.ctx.allocator.free(url);
        var text: std.ArrayList(u8) = .empty;
        defer text.deinit(allocator);
        try text.appendSlice(allocator, "url(");
        try css.style_values.appendString(url, &text, allocator);
        try text.append(allocator, ')');
        _ = try block.setProperty(.{ .allocator = allocator, .resource_source = source }, "background-image", text.items, "");
    }
    hint.* = .{ .allocator = allocator, .input = owned_input, .source = source, .block = block };
    state.setHint(&hint.header);
    return &hint.block;
}

/// The pseudo-elements beside ::before and ::after that a sheet can give a
/// picture, by their names: `content` for a list item's ::marker, a background
/// for the others (CSS Pseudo-Elements 4; HTML 4.10.5.3.10, 4.11.1, 15.5.14;
/// CSS Positioned Layout 4 for ::backdrop; GitHub #1412). Which of them a rule
/// of the document's gives one is known before any style is read
/// (`State.pictured`), and most pages have none.
pub const PicturedPseudo = enum {
    marker,
    @"first-line",
    @"first-letter",
    placeholder,
    @"file-selector-button",
    backdrop,
    @"details-content",

    /// Whether `element`, the element of `node`, whose computed style is
    /// `style`, has it now. ::first-line is a block container's, whose line may
    /// be in a block inside it (CSS Pseudo-Elements 4, 2.1.1), and is asked for
    /// with no look at what the container holds, as in Chrome 160, whose style of
    /// it asks: Firefox 162 waits for a line of the container's own.
    /// ::first-letter needs a letter, in both.
    fn isOf(self: PicturedPseudo, node: *NodeBase, element: *runtime.Instance, style: *const css.computed_style.ComputedStyle) bool {
        const engine = @import("engine.zig");
        return switch (self) {
            .marker => style.display().list_item,
            .@"first-line" => style.display().isBlockContainer(),
            .@"first-letter" => style.display().isBlockContainer() and hasLetters(node),
            .placeholder => @import("../html_pseudo_classes.zig").matches(element, .placeholder_shown),
            .@"file-selector-button" => isHtml(element, "input") and hasFileType(element),
            .backdrop => engine.inTopLayerOf(element),
            .@"details-content" => isHtml(element, "details"),
        };
    }
};

pub const PicturedPseudos = std.EnumSet(PicturedPseudo);

fn isHtml(element: *runtime.Instance, local_name: []const u8) bool {
    const data = element_data.of(element) orelse return false;
    return data.name.isHtml() and std.mem.eql(u8, data.localName(), local_name);
}

fn hasFileType(element: *runtime.Instance) bool {
    const data = element_data.of(element) orelse return false;
    const attribute = data.findAttribute(null, "type") orelse return false;
    return std.ascii.eqlIgnoreCase(attribute.value, "file");
}

/// Whether a text under `node` has a character that is no white space, outside
/// of what HTML never shows. (Styles that hide one are not looked at: what comes
/// of it is a picture that is asked for early.)
fn hasLetters(node: *NodeBase) bool {
    var walk: @import("../tree_helpers.zig").ShadowIncludingWalk = .init(node);
    while (walk.next()) |at| {
        if (!at.isText()) continue;
        const text = @import("../character_data.zig").dataOf(at.registeredInstance() orelse continue) orelse continue;
        if (std.mem.trim(u8, text, " \t\n\r\x0c").len == 0) continue;
        const around = (at.parent_node orelse return true).registeredInstance() orelse return true;
        if (isHtml(around, "style") or isHtml(around, "script")) continue;
        return true;
    }
    return false;
}

/// Request equivalence within ONE document/security context. The use, not
/// the URL's spelling, supplies destination/CORS/credentials. Referrer
/// provenance remains significant even for equal absolute URLs.
pub const RequestKey = struct {
    url: []const u8,
    referrer: ?[]const u8 = null,
    referrer_policy: fetch.internal.ReferrerPolicy = .empty,
    destination: fetch.internal.Destination = .image,
    mode: fetch.internal.RequestMode = .no_cors,
    credentials: fetch.internal.CredentialsMode = .include,
    origin_clean: bool = true,
    /// The request's integrity metadata: an integrity() modifier's string
    /// (CSS Values 5 §4.1.1), "" for none. Borrowed in a lookup key, owned
    /// by a cache entry's clone.
    integrity: []const u8 = "",

    pub fn eql(self: RequestKey, other: RequestKey) bool {
        return std.mem.eql(u8, self.url, other.url) and
            optionalStringEqual(self.referrer, other.referrer) and
            self.referrer_policy == other.referrer_policy and
            self.destination == other.destination and
            self.mode == other.mode and
            self.credentials == other.credentials and
            self.origin_clean == other.origin_clean and
            std.mem.eql(u8, self.integrity, other.integrity);
    }

    pub fn clone(self: RequestKey, allocator: Allocator) Allocator.Error!RequestKey {
        var copy = self;
        copy.url = try allocator.dupe(u8, self.url);
        errdefer allocator.free(copy.url);
        copy.referrer = if (self.referrer) |referrer| try allocator.dupe(u8, referrer) else null;
        errdefer if (copy.referrer) |referrer| allocator.free(referrer);
        copy.integrity = if (self.integrity.len != 0) try allocator.dupe(u8, self.integrity) else "";
        return copy;
    }

    pub fn deinit(self: RequestKey, allocator: Allocator) void {
        allocator.free(self.url);
        if (self.referrer) |referrer| allocator.free(referrer);
        if (self.integrity.len != 0) allocator.free(self.integrity);
    }
};

/// CSS Values 4 §4.5.4 "fetch a style resource" step 5, "apply any URL
/// request modifier steps that apply to this request": CSS Values 5
/// §4.1.1's - cross-origin() sets the mode to "cors" and the credentials
/// mode to "include" (use-credentials) or "same-origin" (anonymous);
/// integrity() sets the integrity metadata (borrowed from `modifiers`);
/// referrer-policy() sets the referrer policy. Steps 3-4's mode and
/// credentials stand where no modifier changes them.
pub fn applyModifiers(key: *RequestKey, modifiers: css.style_values.RequestModifiers) void {
    if (modifiers.cross_origin) |value| {
        key.mode = .cors;
        key.credentials = switch (value) {
            .use_credentials => .include,
            .anonymous => .same_origin,
        };
    }
    if (modifiers.integrity) |value| key.integrity = value;
    if (modifiers.referrer_policy) |value| key.referrer_policy = fetch.internal.policy_container.parseReferrerPolicyHeader(value.name());
}

fn optionalStringEqual(a: ?[]const u8, b: ?[]const u8) bool {
    if (a) |left| return if (b) |right| std.mem.eql(u8, left, right) else false;
    return b == null;
}

pub const KeyContext = struct {
    pub fn hash(_: KeyContext, key: RequestKey) u64 {
        var hasher = std.hash.Wyhash.init(0);
        std.hash.autoHash(&hasher, key.url.len);
        hasher.update(key.url);
        std.hash.autoHash(&hasher, key.referrer != null);
        if (key.referrer) |referrer| {
            std.hash.autoHash(&hasher, referrer.len);
            hasher.update(referrer);
        }
        std.hash.autoHash(&hasher, key.referrer_policy);
        std.hash.autoHash(&hasher, key.destination);
        std.hash.autoHash(&hasher, key.mode);
        std.hash.autoHash(&hasher, key.credentials);
        std.hash.autoHash(&hasher, key.origin_clean);
        std.hash.autoHash(&hasher, key.integrity.len);
        hasher.update(key.integrity);
        return hasher.final();
    }

    pub fn eql(_: KeyContext, a: RequestKey, b: RequestKey) bool {
        return a.eql(b);
    }
};

/// What the fetch of an image, or of an SVG document, that a document's styles
/// use holds back: the document's load event, if the load was under way as the
/// fetch began, until the fetch has ended (GitHub #1418). As for an img, and as
/// a font's (font_loading, `FaceLoad.beginLoadEventDelay`): in Blink a request of
/// the document's ResourceFetcher, in Gecko one of its load group. One that a
/// frame of a loaded page finds holds nothing, nor does a data: URL, whose bytes
/// the page has (Blink's ResourceFetcher makes it at once,
/// CreateResourceForStaticData), but for a picture that has a place in the page:
/// that is as large as it is by the load event, in all three (Entry.sized).
pub const LoadDelay = struct {
    /// Null when nothing is held back.
    document: ?*runtime.Instance = null,
    generation: u64 = 0,

    pub fn begin(self: *LoadDelay, document: *runtime.Instance, url: []const u8) void {
        if (!std.mem.startsWith(u8, url, "data:")) self.beginFor(document);
    }

    fn beginFor(self: *LoadDelay, document: *runtime.Instance) void {
        const lifecycle = @import("../document_lifecycle.zig");
        if (self.document != null or !lifecycle.loadUnderWay(document)) return;
        self.* = .{ .document = document, .generation = runtime.SlabAllocator.generationOf(document) };
        lifecycle.delayLoadEvent(document);
    }

    /// On every path that the fetch ends by. A document that is gone is skipped.
    pub fn end(self: *LoadDelay) void {
        const document = self.document orelse return;
        self.document = null;
        if (document_activity.activity(document, self.generation) == .gone) return;
        @import("../document_lifecycle.zig").undelayLoadEvent(document);
    }
};

/// Whether a picture that the styles of `document` use is on its way.
pub fn awaitsImage(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const state = engine.resourceState() orelse return false;
    var entries = state.cache.entries.valueIterator();
    while (entries.next()) |entry| if (entry.*.status == .pending) return true;
    return false;
}

/// Whether something that the styles of `document` use is on its way, and holds
/// its load event back: an image, an SVG document or a face of its font set. A
/// frame may have asked for it, when the load was about to come.
pub fn holdsLoad(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const state = engine.resourceState() orelse return false;
    var entries = state.cache.entries.valueIterator();
    while (entries.next()) |entry| if (entry.*.delay.document != null) return true;
    if (state.svg.holdsLoad()) return true;
    return if (state.fontSet()) |set| set.holdsLoad() else false;
}

/// A cache entry is address-stable while an asynchronous fetch refers to it.
pub const Entry = struct {
    key: RequestKey,
    /// `wanted`: a layout asked how large it is before the rendering step that asks for it (`sizeOfPicture`).
    status: enum { wanted, pending, complete, failed } = .pending,
    /// How large the image is that it brought, whatever its status says (as for an img); null where there is none, or none that the platform can read.
    size: ?available_images.Size = null,
    /// That image's file, for a picture of the page (`pictureOf`).
    encoded: ?*available_images.Encoded = null,
    /// The pseudo-elements that a layout found without this picture, by their numbers (dom.layout_source.idOf): it hears of them when it comes.
    waiting: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
    handle: ?*fetch.algorithms.AsyncFetch = null,
    /// Non-owning back link to the document that owns this entry. Its
    /// generation fences forced teardown; no fetch keeps a document alive.
    document: ?*runtime.Instance = null,
    document_generation: u64 = 0,
    abort_marked: bool = false,
    /// It was asked for as a picture in generated content or as a list's marker, which has room in the page (generated_pictures.zig).
    sized: bool = false,
    delay: LoadDelay = .{},

    /// CSS Values 4 §4.5.4, fetch a style resource, steps 2–8. URL
    /// resolution (step 1) already happened while computing the value.
    pub fn start(self: *Entry, document: *runtime.Instance, initiator: fetch.internal.InitiatorType) !void {
        self.document = document;
        self.document_generation = runtime.SlabAllocator.generationOf(document);
        errdefer self.status = .failed;
        const allocator = document.ctx.allocator;
        const request = try fetch.internal.InternalRequest.init(allocator, self.key.url);
        var owned = true;
        defer if (owned) request.deinit();
        request.destination = self.key.destination;
        request.mode = self.key.mode;
        request.credentials_mode = self.key.credentials;
        request.use_url_credentials = true;
        request.referrer_policy = self.key.referrer_policy;
        // Step 5: an integrity() modifier's metadata.
        try request.setIntegrityMetadata(self.key.integrity);
        request.initiator_type = if (self.key.origin_clean) initiator else null;
        const realm_record = document.ctx.getRealm() orelse return error.InvalidState;
        const global: *runtime.Instance = @ptrCast(@alignCast(realm_record.global_object orelse return error.InvalidState));
        var client = try @import("../global_settings.zig").requestClient(global);
        defer client.deinit();
        try fetch.internal.populateRequestFromClient(request, client.request);
        // Browser majority (Chrome/Firefox, css-integration/image and
        // font-face): even a no-CORS image uses its declaring external
        // sheet's referrer and response policy. The empty policy defers to
        // the client's policy container, as for stylesheet @imports.
        if (self.key.referrer) |referrer| try request.setReferrerUrl(referrer);
        if (self.sized) self.delay.beginFor(document) else self.delay.begin(document, self.key.url);
        errdefer self.delay.end();
        owned = false;
        self.handle = try fetch.algorithms.AsyncFetch.start(allocator, request, .{}, @import("../agent_fetches.zig").of(document.ctx), .{
            .context = self,
            .done = done,
            .alive = alive,
            .gone = gone,
            .finished = finished,
        });
    }

    fn alive(context: *anyopaque) bool {
        const self: *Entry = @ptrCast(@alignCast(context));
        const document = self.document orelse return false;
        return document_activity.activity(document, self.document_generation) != .gone;
    }

    fn gone(context: *anyopaque) void {
        const self: *Entry = @ptrCast(@alignCast(context));
        self.handle = null;
        self.status = .failed;
        self.delay.end();
    }

    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Entry = @ptrCast(@alignCast(context));
        // Last: it may be all that the load event waited for.
        defer self.delay.end();
        var result = outcome catch {
            self.status = .failed;
            return;
        };
        defer result.deinit();
        self.status = if (result.response.response_type != .@"error" and fetch.internal.isOkStatus(result.response.status)) .complete else .failed;
        const document = self.document orelse return;
        if (self.key.destination != .image) return;
        self.size = available_images.sizeOfResponse(result.response, runtime.allocatorOf(document));
        if (self.size) |size| {
            self.encoded = available_images.encodedOf(result.response, runtime.allocatorOf(document));
            self.tellLayout(document);
            if (self.encoded) |encoded| @import("../paint_timing.zig").pictureCame(document, &.{ .size = size, .encoded = encoded });
        }
    }

    /// The picture is there: what `document`'s layout has without it is read again, and an update of the rendering looks at what moved.
    fn tellLayout(self: *Entry, document: *runtime.Instance) void {
        if (self.waiting.count() == 0) return;
        for (self.waiting.keys()) |number| {
            const resolved = layout_source.resolve(document, .{ .id = number }) orelse continue;
            if (!isElementIn(instance_bridge.getNodeBase(resolved.node) orelse continue, document)) continue;
            if (@import("element_style.zig").existingOf(resolved.node)) |state| if (resolved.pseudo == .none) {
                // (An element that shows the picture in the place of what is in it.)
                state.layout.own = true;
            } else state.layout.markPseudo(layout_source.pseudoName(resolved.pseudo));
            layout_source.changed(resolved.node, .style);
        }
        self.waiting.clearRetainingCapacity();
        @import("../update_the_rendering.zig").boxesMayMove(document);
    }

    fn finished(context: *anyopaque) void {
        const self: *Entry = @ptrCast(@alignCast(context));
        self.handle = null;
    }

    fn cancel(self: *Entry) void {
        self.abort_marked = false;
        if (self.handle) |handle| {
            self.handle = null;
            handle.terminate();
            self.status = .failed;
        }
        self.delay.end();
    }

    fn deinit(self: *Entry, allocator: Allocator) void {
        self.cancel();
        if (self.encoded) |encoded| encoded.release();
        self.key.deinit(allocator);
        self.waiting.deinit(allocator);
        allocator.destroy(self);
    }
};

/// Allocated only for a style resource or external SVG reference. This is
/// owned by StyleEngine.Rare; its document pointer is a back link, not a hold.
pub const State = struct {
    /// An element of `touched`, by address and generation: it may be gone, or
    /// in another document, before the selection looks.
    pub const Touched = struct {
        element: *runtime.Instance,
        generation: u64,
        below: bool,

        /// Its node, while it is an element of `document`'s.
        pub fn nodeIn(self: *const Touched, document: *runtime.Instance) ?*NodeBase {
            if (runtime.SlabAllocator.generationOf(self.element) != self.generation) return null;
            const node = instance_bridge.getNodeBase(self.element) orelse return null;
            return if (isElementIn(node, document)) node else null;
        }
    };
    /// A page that restyles more than this at once walks its elements for it
    /// anyway.
    const most_touched = 4096;

    allocator: Allocator,
    document: *runtime.Instance,
    document_generation: u64,
    /// Sharing storage with SVG's cache does not establish CSS interest.
    /// Only resource-bearing styles opt into mutation-triggered style walks.
    css_interested: bool = false,
    /// Weak notification link: Document owns its FontFaceSet. A requested
    /// empty set needs one ready turn, but no mutation-driven style walks.
    font_set: ?*runtime.Instance = null,
    font_set_generation: u64 = 0,
    /// The set has a face that nobody asked for, as far as is known: only then may a text or a style need one.
    font_interested: bool = false,
    pending: bool = false,
    /// The pseudo-elements to which a rule of the document's sheets may give a
    /// picture, as of the last selection, and the sheets' version then.
    pictured: PicturedPseudos = .empty,
    pictured_of: ?u64 = null,
    /// The styles the last rendering step's selection read (tests: GitHub
    /// #119, engine.ResourceSelection).
    last_selection_reads: usize = 0,
    /// And those of every step so far.
    selection_reads: usize = 0,
    /// Whose images and fonts may be others than the last complete selection
    /// found: what the next one looks at (`touch`; GitHub #314). An element may
    /// be in it more than once.
    touched: std.ArrayList(Touched) = .empty,
    /// The elements and texts that would show a letter where a line of theirs ends for which nobody has asked for the font (font_loading.selectLineEnds): asked about at each new layout.
    /// By their generations.
    line_ends: std.AutoArrayHashMapUnmanaged(*runtime.Instance, u64) = .empty,
    /// The layout that was asked last.
    lines_asked: u32 = 0,
    /// The next selection looks at every element for its images: the first one,
    /// after a change of sheets that may give any element another style, after a
    /// step that did not complete, and where more were touched than a list is
    /// good for.
    every_image: bool = true,
    /// And at every text for the faces it needs: then, and where the set has a
    /// face that nobody asked for yet, or one of a family could not be had, and
    /// some text names its family.
    every_text: bool = true,
    /// How many of `touched` a read of a box has looked at the texts of (`fontsForRead`): the next look is at those behind them, and at all of them for their images.
    texts_looked: usize = 0,
    /// Sheets of the document brought @font-face rules, or took some: its font
    /// set is gone over before anything is looked at.
    face_rules_moved: bool = true,
    /// The document's font set waits to hear that the step is over (`Set.environmentReady`).
    set_waits: bool = false,
    /// The document is in a frame that had no box at the last step that would have looked: nothing in it is shown, and no image and no
    /// font is asked for before the frame is displayed (`renderingSteps`; GitHub #2235).
    unshown: bool = false,
    /// A selection runs: what it resolves itself it looks at (`touch`).
    selecting: bool = false,
    /// The elements that an animation brings something to.
    animated: animated_resources.Looked = .{},
    /// Debug: what is found now is known already (`auditSelection`).
    auditing: bool = false,
    cache: Cache,
    svg: svg_resources.Cache,
    fonts: ?*font_loading.ResourceCache = null,

    pub fn create(allocator: Allocator, document: *runtime.Instance) Allocator.Error!*State {
        const state = try allocator.create(State);
        state.* = .{
            .allocator = allocator,
            .document = document,
            .document_generation = runtime.SlabAllocator.generationOf(document),
            .cache = Cache.init(allocator),
            .svg = svg_resources.Cache.init(allocator),
        };
        return state;
    }

    pub fn destroy(self: *State) void {
        self.touched.deinit(self.allocator);
        self.line_ends.deinit(self.allocator);
        self.animated.deinit(self.allocator);
        if (self.fonts) |fonts| {
            fonts.deinit();
            self.allocator.destroy(fonts);
        }
        self.svg.deinit();
        self.cache.deinit();
        self.allocator.destroy(self);
    }

    pub fn ensureFontCache(self: *State) Allocator.Error!*font_loading.ResourceCache {
        if (self.fonts) |fonts| return fonts;
        const fonts = try self.allocator.create(font_loading.ResourceCache);
        fonts.* = font_loading.ResourceCache.init(self.allocator);
        self.fonts = fonts;
        return fonts;
    }

    pub fn invalidate(self: *State) void {
        if (self.css_interested or self.font_interested) self.ask();
    }

    /// The next frame selects.
    pub fn ask(self: *State) void {
        if (self.pending or document_activity.activity(self.document, self.document_generation) == .gone) return;
        self.pending = true;
        // Whether there is anything to look at is seen when the task is over (`waits`).
        @import("../update_the_rendering.zig").noteChange(self.document);
    }

    pub fn noteInterest(self: *State) void {
        // Nothing was noted before.
        if (!self.css_interested) {
            self.touchAll();
            self.face_rules_moved = true;
        }
        self.css_interested = true;
        self.invalidate();
    }

    /// `node`, an element or a text, is one of `line_ends`.
    pub fn keepLineEnds(self: *State, node: *runtime.Instance) Allocator.Error!void {
        try self.line_ends.put(self.allocator, node, runtime.SlabAllocator.generationOf(node));
        // The next change is looked at, whoever waited until now (update_the_rendering.look).
        @import("../refcount.zig").watchRendering(self.document, true);
    }

    /// Whether what the document's styles use is looked for at all.
    pub fn interested(self: *const State) bool {
        return self.css_interested or self.font_interested;
    }

    /// `element` may use other images and fonts from here on: it, or a pseudo-element of it, was given another style (the engine,
    /// where it keeps the new one), a text that is shown in it is another, or a control's value is. Every way to another image
    /// or font of one element is one of these, so the next selection looks at those that were touched and at no other: Blink
    /// selects an element's images where its style is made (StyleResolver::ResolveStyle ends with LoadPendingResources), and
    /// here the first request is the rendering step's, whoever made the style. `below`: so may everything in it. Its contents
    /// were skipped and are shown now, or an animation gives it another value that it hands down.
    pub fn touch(self: *State, element: *runtime.Instance, below: bool) void {
        if (self.selecting or self.every_image and self.every_text) return;
        // What is under one of a shadow tree in the flat tree may be elsewhere in the document, for a slot has the children of the host.
        if (below and (instance_bridge.getNodeBase(self.document) orelse return).documentBits().shadow_trees_seen and isInShadowTree(element)) return self.touchAll();
        const items = self.touched.items;
        if (items.len > self.texts_looked) {
            // Script restyles one element over and over.
            const last = &items[items.len - 1];
            if (last.element == element and last.generation == runtime.SlabAllocator.generationOf(element)) {
                last.below = last.below or below;
                return;
            }
            if (items.len == most_touched) return self.touchAll();
        }
        self.touched.append(self.allocator, .{ .element = element, .generation = runtime.SlabAllocator.generationOf(element), .below = below }) catch self.touchAll();
    }

    /// `slot` is given other nodes: the texts that are assigned to it are others, and its own children, which stand in where nothing
    /// is, may be shown now and were not.
    pub fn slotChanged(self: *State, slot: *NodeBase) void {
        self.touch(slot.registeredInstance() orelse return, slot.firstChild() != null);
        self.invalidate();
    }

    /// `node` may be shown now and was not, with the style that it had, and so all that is in it: it came to a slot or went from
    /// one, or is the summary that a closed details shows.
    pub fn placed(self: *State, node: *NodeBase) void {
        if (!self.interested() or node.node_type != NodeBase.ELEMENT_NODE) return;
        self.touch(node.registeredInstance() orelse return, true);
    }

    /// The style of `element`, or of a pseudo-element of it, was made again: `now` in the place of `was` (null: it had none). It is
    /// touched where it may use another image or font than before, and only there: a class on the body of a page makes every
    /// style in it again, and hardly ever brings a picture. `shown_again`: it, or what it generates, is shown and was not, or the
    /// other way round. `below`: as in `touch`. `generates`: a rule makes a ::before or an ::after of the element.
    ///
    /// Its first style touches it where that may name a picture, or its text may need a face: most elements of a list that is made anew have
    /// neither (GitHub #1975).
    pub fn styleMade(self: *State, element: *runtime.Instance, pseudo: bool, was: ?*const css.computed_style.ComputedStyle, now: *const css.computed_style.ComputedStyle, shown_again: bool, generates: bool, below: bool) void {
        if (!self.interested()) return;
        const others = if (was) |before| shown_again or usesOthers(before, now) else self.font_interested or generates or mayNamePicture(now);
        if (!others and !below and (pseudo or !self.mayHavePictured(element, now))) return;
        self.touch(element, below);
    }

    /// Whether the element whose style is `style` may have one of the pseudo-elements to which a sheet gives a picture. Nobody makes
    /// the style of a ::first-line anew because another rule is for it: that its element's own was made again is all that says so.
    fn mayHavePictured(self: *const State, element: *runtime.Instance, style: *const css.computed_style.ComputedStyle) bool {
        var pictured = self.pictured.iterator();
        while (pictured.next()) |one| if (one == .@"first-letter" and style.display().isBlockContainer() or one != .@"first-letter" and one.isOf(instance_bridge.getNodeBase(element) orelse return true, element, style)) return true;
        return false;
    }

    /// A text in `parent` came, or has other characters, which may need another face: the element that shows it is touched, a
    /// shadow root's host. Its first letter may be that of each block around it, where a sheet gives one a picture. A page with
    /// neither a web font nor that looks for none.
    pub fn textsChanged(self: *State, parent: *NodeBase) void {
        const lettered = self.pictured.contains(.@"first-letter");
        if (!self.font_interested and !lettered) return;
        const up = @import("../refcount.zig").hostIncludingParent;
        var shows = if (parent.node_type == NodeBase.ELEMENT_NODE) parent else up(parent) orelse return;
        self.touch(shows.registeredInstance() orelse return, false);
        if (lettered) while (up(shows)) |around| : (shows = around) {
            if (around.node_type == NodeBase.ELEMENT_NODE) self.touch(around.registeredInstance() orelse continue, false);
        };
        self.invalidate();
    }

    /// The value or the placeholder of a control is another one: its text may need another face, and its ::placeholder, shown now, has a picture.
    pub fn readsControls(self: *const State) bool {
        return self.font_interested or self.pictured.contains(.placeholder);
    }

    /// Have `pictured` say what the sheets of now give. True where they give a pseudo-element a picture that none gave one before:
    /// the elements that have it kept their own styles, and none was touched for it.
    fn picturedCame(self: *State, style_engine: *const StyleEngine) bool {
        if (self.pictured_of) |version| if (version == style_engine.sheets_version and !self.every_image) return false;
        self.pictured_of = style_engine.sheets_version;
        const before = self.pictured;
        self.pictured = style_engine.picturedPseudos();
        return !self.pictured.subsetOf(before);
    }

    /// What `picturedCame` will tell the next selection, once the styles are up to date with the document's sheets.
    fn picturesCome(self: *State, style_engine: *const StyleEngine) bool {
        const before = self.pictured;
        if (!self.picturedCame(style_engine)) return false;
        self.pictured = before;
        self.pictured_of = null;
        return true;
    }

    /// Every element may.
    pub fn touchAll(self: *State) void {
        self.every_image = true;
        self.touchTexts();
        self.texts_looked = 0;
        self.touched.clearAndFree(self.allocator);
    }

    /// Every text may need a face that was not asked for. What brings one gives no element another image.
    pub fn touchTexts(self: *State) void {
        self.every_text = true;
    }

    /// @font-face rules came to the document's sheets, or went (StyleEngine.restyleChanged).
    pub fn faceRulesMoved(self: *State) void {
        self.face_rules_moved = true;
        self.invalidate();
    }

    pub fn fontSet(self: *State) ?*font_loading.Set {
        const instance = self.font_set orelse return null;
        if (runtime.SlabAllocator.generationOf(instance) != self.font_set_generation) return null;
        return hooks.fontSetOf(instance);
    }
};

/// The values that a selection reads: what names an image or a document (`selectStyleResources`, `selectSvgReferences`), what
/// chooses a face for a text (font_loading.UsedFonts), and what says whether there is a box to show either in.
const read_longhands = [_]css.properties.Longhand{
    .background_image, .shape_outside, .border_image_source, .list_style_image, .cursor,      .content,    .fill,       .stroke,  .marker_start,       .marker_mid, .marker_end,
    .clip_path,        .filter,        .mask_image,          .font_family,      .font_weight, .font_style, .font_width, .display, .content_visibility, .contain,
    // What stands where a line ends (font_loading.selectLineEnds).
       .text_overflow,
    .block_ellipsis,   .max_lines,     .hyphenate_character,
};

/// The first of `read_longhands` that choose no picture: what chooses a face, and what says whether there is a box.
const first_of_others = std.mem.indexOfScalar(css.properties.Longhand, &read_longhands, .font_family).?;

/// Whether an element, or a pseudo-element, whose style is `style` may use a picture or another document: a value that is a keyword or a color is
/// none, as every initial value of these is.
fn mayNamePicture(style: *const css.computed_style.ComputedStyle) bool {
    inline for (read_longhands[0..first_of_others]) |property| switch (style.get(property)) {
        .keyword, .color => {},
        else => return true,
    };
    return false;
}

/// Whether an element whose style is `now` may use another image or another font than with `was`. A url() is another one with another
/// base URL or another referrer, though it reads the same (css.computed_style.interchangeable).
fn usesOthers(was: *const css.computed_style.ComputedStyle, now: *const css.computed_style.ComputedStyle) bool {
    if (was == now) return false;
    // A group that both have is the same in all of its values: most styles that are made again differ in one or two.
    inline for (comptime groupsOf(&read_longhands)) |group| {
        const a = was.slots[group];
        const b = now.slots[group];
        if (a != b) inline for (read_longhands) |property| {
            const place = comptime css.computed_style.groups.location[@backingInt(property)];
            if (comptime place.group != group) continue;
            if (!css.computed_style.identical(a[place.index], b[place.index]) and !css.computed_style.interchangeable(css.style_values.Value, a[place.index], b[place.index])) return true;
        };
    }
    return false;
}

/// The groups of a computed style in which `properties` are, each once.
fn groupsOf(comptime properties: []const css.properties.Longhand) []const usize {
    comptime {
        var found: []const usize = &.{};
        for (properties) |property| {
            const group: usize = css.computed_style.groups.location[@backingInt(property)].group;
            if (std.mem.indexOfScalar(usize, found, group) == null) found = found ++ [_]usize{group};
        }
        return found;
    }
}

/// Font Loading 3 §3.1 environment changes only notify a set that already
/// exists. In particular, releasing a stylesheet never constructs fonts.
/// What a sheet brings to the styles was told when it was made
/// (StyleEngine.sheetsChanged): the end of its load is the font set's to
/// hear of, and nobody else's.
pub fn fontEnvironmentChanged(document: *runtime.Instance) void {
    const style = hooks.engineOf(document) orelse return;
    const state = style.resourceState() orelse return;
    const set = state.fontSet() orelse return;
    set.environmentChanged();
}

/// What is in `element` is shown from now on, and no style in it is another for that: an object gave up its picture, or its page, and shows its
/// own contents (HTML 15.4.1). The next frame looks for their images and fonts (GitHub #1717).
pub fn contentsShown(element: *runtime.Instance) void {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    const style = hooks.engineOf(document) orelse return;
    const state = style.resourceState() orelse return;
    if (!state.interested()) return;
    state.touch(element, true);
    state.invalidate();
}

pub fn installHooks() void {
    @import("../adopting_steps.zig").install(backgroundAdopted);
    @import("../document_fetches.zig").install(.{
        .discard = discardRealm,
        .prepare_abort = prepareAbort,
        .abort = abortDocument,
    });
}

fn backgroundAdopted(element: *runtime.Instance, _: ?*runtime.Instance) void {
    const state = @import("element_style.zig").existingOf(element) orelse return;
    if (state.backgroundHint() == null) return;
    state.dropBackgroundHint();
    state.dropCache();
}

fn discardRealm(_: runtime.Context) void {
    // Document's StyleEngine owns and cancels the cache during its teardown.
}

fn prepareAbort(document: *runtime.Instance) bool {
    const engine = hooks.engineOf(document) orelse return false;
    const state = engine.resourceState() orelse return false;
    var marked = state.svg.markAbort();
    if (state.fonts) |fonts| marked = fonts.markAbort() or marked;
    var entries = state.cache.entries.valueIterator();
    while (entries.next()) |entry| {
        entry.*.abort_marked = entry.*.handle != null;
        marked = marked or entry.*.abort_marked;
    }
    return marked;
}

fn abortDocument(document: *runtime.Instance) void {
    const engine = hooks.engineOf(document) orelse return;
    const state = engine.resourceState() orelse return;
    if (state.fonts) |fonts| fonts.abortMarked();
    state.svg.abortMarked();
    var entries = state.cache.entries.valueIterator();
    while (entries.next()) |entry| if (entry.*.abort_marked) entry.*.cancel();
}

/// What is asked of a text. An allocation-free scan of its functions, not a CSS
/// parser or cascade; escaped names go through the existing tokenizer's name
/// comparison.
const Asked = enum {
    /// Whether it names a resource itself: url(), src(), an image-set(), or
    /// @font-face. Where no text of a page does, none of its styles uses one:
    /// a var() stands for what is written somewhere, in a sheet, a style
    /// attribute, a script's initial value; an attr() stands for no address
    /// (CSS Values 5 8.7.2), and an env() neither.
    names,
    /// Or whether a function in it may be given one at computed-value time.
    may_be_given,
};

/// Whether `text`, a value's, names a resource itself (`Asked.names`): what
/// makes its document look for the images, the fonts and the SVG documents that
/// its styles use (`State.css_interested`). Nearly every page of today has a
/// var() in its sheets, and most of those stand for colours and lengths (GitHub
/// #1418).
pub fn namesResource(text: []const u8) bool {
    return css.block_text.mayNameResource(text) and tokensSay(.names, text);
}

/// Whether `text` names a resource, or a function in it may be given one (CSS
/// Variables 1 2.1): a url() that var() brings resolves against this
/// declaration's base, which is captured for it as it is parsed. Ordinary
/// color/length declarations have neither '(' nor '@' nor '\\'.
pub fn mayHaveResources(text: []const u8) bool {
    if (!opensAny(text)) return false;
    return lookMayHaveResources(&.at(text));
}

/// `mayHaveResources` of a sheet's text: its tokens say it where its bytes do not (css.block_text.namesResource).
pub fn sheetTextMayHaveResources(text: []const u8) bool {
    return sheetTextSays(.may_be_given, text);
}

/// `namesResource` of a sheet's text, which is asked when the sheet arrives.
pub fn sheetTextNamesResource(text: []const u8) bool {
    return sheetTextSays(.names, text);
}

fn sheetTextSays(asked: Asked, text: []const u8) bool {
    const says = css.block_text.namesResource(text, asked == .may_be_given) orelse return tokensSay(asked, text);
    if (builtin.mode == .debug and text.len <= 4096) invariant.assert(says == tokensSay(asked, text), @src());
    return says;
}

/// Whether `text` has a '(', a '@' or a '\\'.
fn opensAny(text: []const u8) bool {
    // (Sixteen bytes and more are looked at together.)
    if (text.len >= 32) return std.mem.indexOfScalar(u8, text, '(') != null or std.mem.indexOfScalar(u8, text, '@') != null or std.mem.indexOfScalar(u8, text, '\\') != null;
    for (text) |c| if (c == '(' or c == '@' or c == '\\') return true;
    return false;
}

/// `mayHaveResources` of the text that `look` is of.
fn lookMayHaveResources(look: *const css.value_text.Look) bool {
    // Most values with a function: `translate(1px, 2px)`, `rgb(1, 2, 3)`.
    if (look.plain) |plain| {
        const may = plain.images or plain.substitution;
        if (builtin.mode == .debug) invariant.assert(may == tokensSay(.may_be_given, look.text), @src());
        return may;
    }
    return opensAny(look.text) and tokensSay(.may_be_given, look.text);
}

fn tokensSay(asked: Asked, text: []const u8) bool {
    var tokens = css.Tokenizer.init(text);
    while (true) {
        const token = tokens.next();
        switch (token.token_type) {
            .eof => return false,
            .url => return true,
            .function => if (css.tokenizer.nameEql(token.value, "url") or
                css.tokenizer.nameEql(token.value, "src") or
                css.tokenizer.nameEql(token.value, "image-set") or
                css.tokenizer.nameEql(token.value, "-webkit-image-set") or
                (asked == .may_be_given and css.substitution.functionId(token.value) != null)) return true,
            .at_keyword => if (css.tokenizer.nameEql(token.value, "font-face")) return true,
            else => {},
        }
    }
}

/// Select a top-level image URL from an ALREADY parsed value. An occurrence
/// inside image-set(), cross-fade() or image() needs that function's typed
/// candidate selection (liaison Q20); discovering its URL is not permission
/// to fetch every candidate. No CSS validity or URL resolution happens here.
pub fn isSimpleImageOccurrence(text: []const u8, range: css.style_values.ResourceUrl.Range) bool {
    if (range.start >= range.end or range.end > text.len) return false;
    var tokens = css.Tokenizer.init(text[0..range.start]);
    var depth: usize = 0;
    while (true) switch (tokens.next().token_type) {
        .eof => return depth == 0,
        // This tokenizer emits '(' separately from the function name.
        .left_paren, .left_bracket, .left_brace => depth += 1,
        .right_paren, .right_bracket, .right_brace => {
            if (depth == 0) return false;
            depth -= 1;
        },
        else => {},
    };
}

/// Attribute names are checked before their values: arbitrary data-* and
/// class changes on documents without resources never scan a value.
pub fn canCarryResource(local_name: []const u8) bool {
    const names = std.StaticStringMap(void).initComptime(comptime blk: {
        var pairs: [resource_attributes.len]struct { []const u8 } = undefined;
        for (resource_attributes, 0..) |name, i| pairs[i] = .{name};
        break :blk pairs;
    });
    return names.has(local_name);
}

/// The attributes, in no namespace, whose value may name a style resource
/// (`canCarryResource`). dom.attribute_change_steps finds them by their
/// static name ids.
pub const resource_attributes = [_][]const u8{
    "style",      "background", "fill",      "stroke", "marker", "marker-start",
    "marker-mid", "marker-end", "clip-path", "mask",   "filter", "cursor",
};

/// `resource_attributes` as a set of name ids: what the insertion step's filter names and its loop
/// asks of each attribute.
pub const resource_names: attribute_names.NameSet = .of(&resource_attributes);

/// `node`'s node document (a Document is its own), read from the node's own
/// document word - not the ownerDocument getter through the generated
/// interface, which the children changed step paid on every mutation of a
/// connected parent, about 150 instructions (lane ins653, [ruling
/// ins653-10]). A document freed under the node reads as none, as the
/// getter's InvalidStateError did through `catch null`.
fn nodeDocument(node: *NodeBase, instance: *runtime.Instance) ?*runtime.Instance {
    if (node.node_type == NodeBase.DOCUMENT_NODE) return instance;
    const document = node.documentInstance() orelse return null;
    if (!node.documentIsLive()) return null;
    return document;
}

fn attributeMayIntroduce(local_name: []const u8, value: ?[]const u8) bool {
    if (!canCarryResource(local_name)) return false;
    const text = value orelse return false;
    return if (std.mem.eql(u8, local_name, "background")) text.len != 0 else namesResource(text);
}

/// An element's `background` attribute changed (in no namespace): the hint
/// read from it goes.
pub fn backgroundChanged(element: *runtime.Instance) void {
    if (@import("element_style.zig").existingOf(element)) |state| state.dropBackgroundHint();
}

/// DOM handle-attribute-changes, for a connected `element` whose node
/// document is `document_node`: invalidate, never resolve style or fetch.
/// `carries`: the attribute is in no namespace and `canCarryResource`.
pub fn attributeChanged(element: *runtime.Instance, document_node: *NodeBase, local_name: []const u8, value: ?[]const u8, carries: bool) void {
    const engine, const document = uninterested(document_node) orelse return;
    if (!carries or !attributeMayIntroduce(local_name, value)) return;
    if (std.mem.eql(u8, local_name, "background") and !isBackgroundHintElement(element)) return;
    noteInterestOf(engine, document);
}

/// `attributeChanged` for the style attribute of a connected `element` when
/// CSSOM changed its declarations and nobody has read the text: they say
/// whether it may name a resource.
pub fn inlineStyleChanged(element: *runtime.Instance, document_node: *NodeBase) void {
    const engine, const document = uninterested(document_node) orelse return;
    if (inlineMayHaveResources(element)) noteInterestOf(engine, document);
}

/// `inlineStyleChanged` for a write of CSSOM's to the element of `write`:
/// `plain` when what it wrote names no resource. Whatever else its block
/// declares was asked when it was written, or when the element came into the
/// document (`insertionSteps`).
pub fn inlineStyleWritten(engine: *StyleEngine, write: *const @import("../element_attributes.zig").StyleWrite, plain: bool) void {
    if (engine.resourceState()) |state| {
        state.invalidate();
        if (state.css_interested) return;
    }
    if (plain or !inlineMayHaveResources(write.element)) return;
    noteInterestOf(engine, write.document.registeredInstance() orelse return);
}

/// An attribute of a connected element of `document_node` changed: what the
/// document found is stale. Its engine and itself, when nothing has said yet
/// that its styles may use a resource.
fn uninterested(document_node: *NodeBase) ?struct { *StyleEngine, *runtime.Instance } {
    const document = document_node.registeredInstance() orelse return null;
    const engine = hooks.engineOf(document) orelse return null;
    if (engine.resourceState()) |state| {
        state.invalidate();
        if (state.css_interested) return null;
    }
    return .{ engine, document };
}

fn noteInterestOf(engine: *StyleEngine, document: *runtime.Instance) void {
    const state = engine.ensureResourceState(document) catch return;
    state.noteInterest();
}

/// `namesResource` of the text of `element`'s inline block, asked of its
/// declarations one by one. A Debug build asks the text too, where it is made
/// (engine.checkInlineText).
pub fn inlineMayHaveResources(element: *runtime.Instance) bool {
    const state = @import("element_style.zig").existingOf(element) orelse return false;
    return blockNamesResource(if (state.inline_block) |*block| block else return false);
}

/// Whether a declaration of `block`, a rule's or a style attribute's, names a
/// resource.
fn blockNamesResource(block: *const css.declarations.DeclarationBlock) bool {
    for (block.entries.items) |*entry| if (entryNamesResource(entry)) return true;
    return false;
}

/// Whether a declaration names a resource. (`css.declarations.Entry.maySay` has the kinds of value that may.)
pub fn entryNamesResource(entry: *const css.declarations.Entry) bool {
    return switch (entry.*) {
        .typed => |*declaration| switch (declaration.value) {
            .css_wide => false,
            .value => |value| switch (value) {
                .text => |text| namesResource(text.bytes),
                .content => |content| namesResource(content.serialization),
                // What a var() in it falls back to. (`var(--x)` alone falls back to nothing.)
                .pending => |pending| !pending.reference and namesResource(pending.text),
                // CSS Values 4 4.5.4: a typed value keeps the addresses in it
                // when the text is gone.
                else => value.resourceUrls().len != 0,
            },
        },
        // What a var() stands for.
        .custom => |*custom| customNamesResource(custom.value),
        .unparsed => |*unparsed| namesResource(unparsed.value),
    };
}

fn customNamesResource(value: css.custom_properties.Specified) bool {
    return switch (value) {
        .css_wide => false,
        .text => |text| namesResource(text.bytes),
        .pending => |pending| !pending.reference and namesResource(pending.text),
    };
}

/// An inserted subtree can bring resource-bearing inline/presentation
/// attributes that were set while detached: called once per inserted
/// connected element that has one of them, or the attribute another
/// insertion step reads (dom.node_steps `Filter.named`, set by Element's
/// installHooks). It acts on the attributes `canCarryResource` names and
/// reads nothing else of the element, so one without has nothing here: what a sheet's
/// rule names for it is noted when the sheet comes (`sheetChanged`) and
/// looked for again after the insertion (`childrenChanged`).
pub fn insertionSteps(node: *NodeBase) bool {
    if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) return false;
    const element: *runtime.Instance = @ptrCast(@alignCast(instance_bridge.getInstance(node) orelse return false));
    const data = element_data.of(element) orelse return false;
    for (0..data.getAttributeCount()) |index| {
        // A name in no namespace, by its id: nothing decoded for the others.
        const entry = data.data.storedAt(index) orelse break;
        if (!resource_names.has(entry.name)) continue;
        // A style attribute CSSOM set and nobody has read: its declarations
        // say it, and no text is made to ask (dom.element_attributes.styleSet).
        if (entry.value == .unwritten) {
            if (!inlineMayHaveResources(element)) continue;
            inlineStyleChanged(element, node.getNodeDocument() orelse return true);
            return true;
        }
        const attribute = data.attributeAt(index) orelse break;
        if (!attributeMayIntroduce(attribute.local_name, attribute.value)) continue;
        if (std.mem.eql(u8, attribute.local_name, "background") and !isBackgroundHintElement(element)) continue;
        if (std.mem.eql(u8, attribute.local_name, "background")) backgroundChanged(element);
        attributeChanged(element, node.getNodeDocument() orelse return true, attribute.local_name, attribute.value, true);
        return true;
    }
    return false;
}

/// Sheet creation/CSSOM changes only mark interest (`namesResource`). The
/// actual rules and cascade decide which URLs are used at the rendering
/// opportunity.
pub fn sheetMayHaveResources(record: *@import("sheet.zig").SheetRecord) bool {
    return @import("sheet_says.zig").ofSheet(record, .{ .loads = true }).loads;
}

/// Whether `rule` names a resource by what it is, beside its declarations.
pub fn ruleNamesResource(rule: *const @import("rules.zig").Rule) bool {
    return switch (rule.data) {
        .font_face => true,
        // What a var() stands for where nothing else is said: the initial value
        // of a registered property, the default of a custom function's parameter.
        .property => |registration| if (registration.initial_text) |text| namesResource(text) else false,
        .function => |*function| for (function.definition.parameters) |*parameter| {
            if (parameter.default) |value| if (customNamesResource(value)) break true;
        } else false,
        else => false,
    };
}

/// The properties whose pictures `selectElementResources` asks for, and the shorthands that they are written in.
const picture_properties = std.StaticStringMap(void).initComptime(.{
    .{"background"}, .{"background-image"}, .{"border-image"},  .{"border-image-source"},
    .{"mask"},       .{"mask-image"},       .{"-webkit-mask"},  .{"-webkit-mask-image"},
    .{"list-style"}, .{"list-style-image"}, .{"content"},       .{"cursor"},
    .{"clip-path"},  .{"filter"},           .{"shape-outside"}, .{"all"},
});

/// Whether `block`, a rule's for a pseudo-element, may give it a picture: by a resource that it names, or by a var() that may bring one. (That
/// a rule for ::placeholder or ::backdrop takes its color from a var() is the rule on most pages.)
pub fn mayBePictured(block: *const css.declarations.DeclarationBlock) bool {
    for (block.entries.items) |*entry| {
        if (!picture_properties.has(entry.name())) continue;
        if (entryNamesResource(entry)) return true;
        switch (entry.*) {
            .typed => |declaration| if (declaration.value == .value and declaration.value.value == .pending) return true,
            .unparsed => |unparsed| if (mayHaveResources(unparsed.value)) return true,
            .custom => {},
        }
    }
    return false;
}

pub fn sheetChanged(record: *@import("sheet.zig").SheetRecord) void {
    var root = record;
    while (root.parentSheet()) |parent| root = parent;
    const document = if (root.owner_node) |owner|
        (interfaces.Node.get_ownerDocument(owner) catch null) orelse return
    else
        root.constructorDocument() orelse return;
    const engine = hooks.engineOf(document) orelse return;
    // Whose styles it reaches is known where the sheets are built again: each is
    // touched there as it is made anew, or all are (StyleEngine.sheetsRebuilt).
    if (engine.resourceState()) |state| if (state.css_interested) return state.invalidate();
    if (!record.mayLoad()) return;
    sheetNamesFirst(engine, document);
}

/// A sheet of `document` is the first of all that names a resource. No style that was made uses one, then, and those that the sheet gives are still to be
/// made, where each is touched that may (`State.styleMade`), or all are (StyleEngine.sheetsRebuilt): a component that brings the page's first picture is looked
/// at, and not the page around it (GitHub #1975).
fn sheetNamesFirst(engine: *StyleEngine, document: *runtime.Instance) void {
    const is_new = engine.resourceState() == null;
    const state = engine.ensureResourceState(document) catch return;
    if (is_new) state.every_image = false;
    state.css_interested = true;
    state.face_rules_moved = true;
    state.invalidate();
}

/// `sheetChanged` for a sheet that came to a shadow tree of `document` as it is: only the styles that it is for are made again, and
/// what they use is looked for where they are made (`State.touch`).
pub fn sheetJoinedTree(document: *runtime.Instance, record: *@import("sheet.zig").SheetRecord) void {
    if (!record.mayLoad()) return;
    const engine = hooks.engineOf(document) orelse return;
    if (engine.resourceState()) |state| if (state.css_interested) return state.invalidate();
    sheetNamesFirst(engine, document);
}

/// DOM children-changed covers insertion/removal/move and text mutations.
/// A previously discovered resource can start applying after any of them.
/// A generic step for a connected parent (dom.node_steps).
///
/// An element that came is in the style update's walk, and is touched where
/// its style is made. A text is in none (`State.textsChanged`); its new data
/// comes by the style invalidation (invalidation.textChanged).
pub fn childrenChanged(parent: *NodeBase, change: @import("../mutation.zig").ChildrenChange) bool {
    if (!parent.is_connected and parent.node_type != NodeBase.DOCUMENT_NODE) return false;
    const state = (@import("invalidation.zig").engineOfNode(parent.getNodeDocument() orelse return false) orelse return false).resourceState() orelse return false;
    state.textsChanged(parent);
    // One that is moved keeps its style, and is shown where it is now, perhaps, and was not; every style is made again for it.
    if (change == .moved) state.touchAll();
    state.invalidate();
    return true;
}

/// An attribute of the connected element `node` of `document_node` changed, whose name can bring no style resource itself: what
/// the document uses is looked for again where the change gave an element another style. A control may show its value or its
/// placeholder, and a details that is opened shows its contents.
pub fn otherAttributeChanged(node: *NodeBase, document_node: *NodeBase, name: attribute_names.NameId) void {
    const state = (@import("invalidation.zig").engineOfNode(document_node) orelse return).resourceState() orelse return;
    const opens = name == comptime attribute_names.comptimeLocalId("open");
    if (state.readsControls() or opens and state.interested()) if (node.registeredInstance()) |element| state.touch(element, opens);
    state.invalidate();
}

/// Styles of `document` may be others with no change of its tree - a state that selectors read, a sheet, the size of its
/// viewport - and use other images and fonts (dom.update_the_rendering.changed).
pub fn stale(document: *runtime.Instance) void {
    const style_engine = hooks.engineOf(document) orelse return;
    if (style_engine.resourceState()) |state| state.invalidate();
}

/// Tests: the styles the last rendering step's resource selection of
/// `document` read (State.last_selection_reads); null with no selection
/// state.
pub fn lastSelectionReadsForTest(document: *runtime.Instance) ?usize {
    if (!@import("builtin").is_test) @compileError("lastSelectionReadsForTest is for tests");
    const style_engine = hooks.engineOf(document) orelse return null;
    const state = style_engine.resourceState() orelse return null;
    return state.last_selection_reads;
}

/// Tests: the styles that every step's selection of `document` read; null with no selection state.
pub fn selectionReadsForTest(document: *runtime.Instance) ?usize {
    if (!@import("builtin").is_test) @compileError("selectionReadsForTest is for tests");
    return ((hooks.engineOf(document) orelse return null).resourceState() orelse return null).selection_reads;
}

/// The browser's existing native-rendering scheduler asks this without
/// allocating. A document with no resource interest requests no extra frame.
pub fn hasPending(document: *runtime.Instance) bool {
    const style_engine = hooks.engineOf(document) orelse return false;
    const state = style_engine.resourceState() orelse return false;
    return state.pending;
}

/// Whether the next selection has anything to look at, with no style resolved to know it (dom.update_the_rendering, `look`):
/// where it has not, nothing is pending any more, and no update is needed for it.
pub fn waits(document: *runtime.Instance) bool {
    const style_engine = hooks.engineOf(document) orelse return false;
    const state = style_engine.resourceState() orelse return false;
    if (!state.pending) return false;
    // (A change of the documents around it shows it, and they are looked at for that: `watchForBox`.)
    if (state.unshown and !state.set_waits) {
        state.pending = false;
        return false;
    }
    if (state.every_image or state.every_text or state.touched.items.len != 0 or state.face_rules_moved or state.set_waits or state.animated.waits or @import("engine.zig").stylesWait(document)) return true;
    // A script brought the first rule that gives such a pseudo-element a picture, and read the page behind it: its element's own style is the one it was.
    if (state.picturesCome(style_engine)) return true;
    state.pending = false;
    return false;
}

/// Everything that `document` shows is looked at, as its media are now: a page that goes on paper may have pictures and fonts there that no screen has.
pub fn lookAgain(document: *runtime.Instance) Allocator.Error!void {
    const style_engine = hooks.engineOf(document) orelse return;
    const state = style_engine.resourceState() orelse return;
    state.touchAll();
    state.pending = true;
    updateRendering(document);
    // (And as they are on the screen, where they are that again.)
    state.touchAll();
    state.invalidate();
}

/// What `style` shows is asked for, for `page`: of an element of a document that is for paper around it (engine.setPaper) and loads nothing by itself. `text`: what is written there, in the fonts of the
/// page.
pub fn askForPaper(page: *runtime.Instance, style: *const css.computed_style.ComputedStyle, text: []const u8) !void {
    const style_engine = hooks.engineOf(page) orelse return;
    const state = try style_engine.ensureResourceState(page);
    if (!document_activity.fullyActive(page, state.document_generation)) return;
    var shown: Shown = .{ .selection = undefined, .element = page, .known = true };
    try selectStyleResources(state, style, &shown);
    if (text.len != 0) if (state.fontSet()) |set| try font_loading.selectForText(set, style, text);
}

/// Whether the lines of something in `document` may end with a letter for which nobody has asked for the font: who has it so hears of each new layout.
pub fn waitsForLines(document: *runtime.Instance) bool {
    const state = (hooks.engineOf(document) orelse return false).resourceState() orelse return false;
    return state.line_ends.count() != 0 and !state.unshown;
}

/// And there is one that they were not asked about.
pub fn linesMayEndElsewhere(document: *runtime.Instance) bool {
    if (!waitsForLines(document)) return false;
    const number = hooks.layoutNumber(document);
    return number == 0 or number != hooks.engineOf(document).?.resourceState().?.lines_asked;
}

/// Whether what the styles of `document` use is asked for when its frame has a box, and it had none (dom.update_the_rendering `watch`).
pub fn waitsForBox(document: *runtime.Instance) bool {
    const state = (hooks.engineOf(document) orelse return false).resourceState() orelse return false;
    return state.unshown;
}

/// HTML update the rendering, after rAF and its microtasks: resolve used
/// values for connected boxes. runStepsOf only supplies the current realm;
/// this is not a new task, checkpoint or rendering phase (liaison Q1).
pub fn updateRendering(document: *runtime.Instance) void {
    if (!hasPending(document) and !animated_resources.isDue(document) and !(waitsForBox(document) and @import("engine.zig").documentHasBoxes(document)) and !linesMayEndElsewhere(document)) return;
    @import("engine").runStepsOf(document.ctx, renderingSteps, document) catch {};
}

fn renderingSteps(context: ?*anyopaque) void {
    const document: *runtime.Instance = @ptrCast(@alignCast(context orelse return));
    const style_engine = hooks.engineOf(document) orelse return;
    // (None yet: an animation that a script gave an image, on a page that has no other.)
    const state = style_engine.ensureResourceState(document) catch return;
    if (!document_activity.fullyActive(document, state.document_generation)) return;
    state.pending = false;
    state.set_waits = false;
    // What is in a frame that is not displayed has no box, whatever its own styles say: nobody sees an image or a font there, and there may never be anybody
    // (the frames of a news page's ads). They are asked for when it is displayed, whatever has changed until then, as in Chrome 160 and Firefox 162; the WebKit of
    // Safari 27 asks at once. Its fonts are ready meanwhile: none is used.
    state.unshown = !@import("engine.zig").documentHasBoxes(document);
    if (state.unshown) {
        state.touchAll();
        @import("../update_the_rendering.zig").watchForBox(document);
        if (state.fontSet()) |set| set.environmentReady();
        return;
    }
    // The styles that a change made stale are made again first, and what is
    // another then is touched where the engine keeps it. (In a document that
    // declares a transition or an animation the update of its styles, just
    // before this, did it.)
    @import("engine.zig").updateForSelection(document);
    animated_resources.look(state) catch state.touchAll();
    // One selection for both passes: the answers the image pass finds, the
    // font pass shares.
    var selection = ResourceSelection.init(state.allocator);
    defer selection.deinit();
    defer {
        state.last_selection_reads = selection.style_reads;
        @import("../work_counts.zig").addSome(.picture_styles, selection.style_reads);
        state.selection_reads += selection.style_reads;
    }
    select(state, &selection) catch {
        // Allocation failure must not permanently consume the invalidation.
        state.touchAll();
        state.invalidate();
        return;
    };
    // Font selection marks faces loading before the environment can settle.
    if (state.fontSet()) |set| set.environmentReady();
}

/// Whether `fontsForRead` has something to do before a script is told of a box in `document`: asked at each such read.
pub fn fontsWait(style_engine: *StyleEngine, document: *runtime.Instance) bool {
    const state = style_engine.resourceState() orelse return false;
    if (state.unshown) return false;
    if (state.face_rules_moved or style_engine.sheetsWait()) return true;
    // (What a layout read has a style, and its texts are among those that were touched.)
    return state.font_interested and (state.every_text or state.touched.items.len > state.texts_looked or @import("engine.zig").stylesWait(document) and !hooks.layoutOf(document, .is_current));
}

/// A script asks for a box in `document`, in whose realm this runs: the faces that its sheets say now are its set's, and those that its texts need are asked for, as the next frame would. A page
/// looks for its images in its frames alone. (Chrome 160, Firefox 162 and Safari 27.3 ask for a font in the layout that a script forces, too: tests/html/sel667_first_read_fonts_test.zig.)
pub fn fontsForRead(document: *runtime.Instance) void {
    const engine = @import("engine.zig");
    const style_engine = hooks.engineOf(document) orelse return;
    const state = style_engine.resourceState() orelse return;
    // (Who looks at a page now says itself what it uses.)
    if (state.selecting or !document_activity.fullyActive(document, state.document_generation) or !engine.documentHasBoxes(document)) return;
    // The sheets first: whether @font-face rules came is known when they are built.
    if (style_engine.sheetsWait()) _ = style_engine.ensureActive(document) catch return;
    if (!state.face_rules_moved and !state.font_interested) return;
    const set = (documentFaces(state) catch return) orelse return;
    // The layout that the read asks for makes the styles that are to be made, and says so of each (`State.touch`), the lengths of the figures of a face that came just now among them (`Set.figures_wanted`): an update of all of them would go to each element once more. It is made anew only
    // where a face comes with no wait.
    if (!hooks.layoutOf(document, .make_current)) engine.updateForSelection(document);
    state.selecting = true;
    defer state.selecting = false;
    if (!state.font_interested) return;
    const texts: ?[]const State.Touched = if (state.every_text) null else state.touched.items[state.texts_looked..];
    state.every_text = false;
    var selection = ResourceSelection.init(state.allocator);
    defer selection.deinit();
    defer state.selection_reads += selection.style_reads;
    font_loading.selectUsedFonts(set, &selection, .{ .touched = texts }) catch return state.touchTexts();
    state.texts_looked = state.touched.items.len;
    _ = figuresAsked(style_engine);
}

/// Whether `figuresForRead` has something to do before a script is told of a length in the document of `style_engine`, some of which are made of a font's figures: `ex`, `ch` and their like.
pub fn figuresWait(style_engine: *StyleEngine) bool {
    if (style_engine.fontFiguresKept() == null) return false;
    const state = style_engine.resourceState() orelse return false;
    return (state.face_rules_moved or style_engine.rare.?.figures_wanted) and !state.selecting and !state.unshown;
}

/// A script asks for such a length, in whose realm this runs, and for no box: the faces that the sheets of `document` say now are its set's, and the fonts that lengths were made of the figures of are
/// asked for. One that is at hand is there for this answer, then, and not only for the one behind the next box, which would be another in the same script (GitHub #2334). Chrome 160 and Safari 27.3
/// have it so. Firefox 162 has the font later, for boxes too, and it does not change its answer either.
pub fn figuresForRead(document: *runtime.Instance) void {
    const style_engine = hooks.engineOf(document) orelse return;
    const state = style_engine.resourceState() orelse return;
    if (state.selecting or !document_activity.fullyActive(document, state.document_generation)) return;
    const wanted = figuresAsked(style_engine);
    const set = (documentFaces(state) catch return) orelse return;
    if (!wanted) return;
    state.selecting = true;
    defer state.selecting = false;
    font_loading.selectUsedFonts(set, null, .{ .touched = &.{} }) catch return state.touchTexts();
}

/// Whether a length was made of the figures of a font that nobody had asked for, which is done now.
fn figuresAsked(style_engine: *StyleEngine) bool {
    const rare = style_engine.rare orelse return false;
    defer rare.figures_wanted = false;
    return rare.figures_wanted;
}

/// The faces that the sheets of `document` say now are its set's before a canvas measures or draws a text, which asks for those that it needs itself (font_loading.selectForText).
pub fn facesForRead(document: *runtime.Instance) void {
    const style_engine = hooks.engineOf(document) orelse return;
    const state = style_engine.resourceState() orelse return;
    if (state.selecting or !document_activity.fullyActive(document, state.document_generation)) return;
    if (style_engine.sheetsWait()) _ = style_engine.ensureActive(document) catch return;
    if (state.face_rules_moved) _ = documentFaces(state) catch {};
}

/// The images and the fonts of the elements that were touched since the last selection, or of every element, whose styles stand.
fn select(state: *State, selection: *ResourceSelection) !void {
    // A volatile style is another at each read, the selection's own too: those reads are looked at here.
    state.selecting = true;
    defer state.selecting = false;
    var touched = state.touched;
    state.touched = .empty;
    defer if (touched.capacity > 256) touched.deinit(state.allocator) else {
        touched.clearRetainingCapacity();
        state.touched = touched;
    };
    // First the faces that the sheets say now: one that came, or went, has every text looked at.
    const faces = try documentFaces(state);
    // (A length may be made of the figures of a face that came just now: its style is made again, which has the face loaded; `Set.figures_wanted`.)
    if (faces != null and @import("font_figures.zig").areKept(state.document)) @import("engine.zig").updateForSelection(state.document);
    // And the pseudo-elements that they give a picture: a new one is looked for at every element.
    const pictured = if (hooks.engineOf(state.document)) |style_engine| state.picturedCame(style_engine) else false;
    const images: ?[]const State.Touched = if (state.every_image or pictured) null else touched.items;
    const texts: ?[]const State.Touched = if (state.every_text) null else touched.items[state.texts_looked..];
    state.texts_looked = 0;
    // A change of what all are read with may come while this runs (a face that settles at once): it is the next one's.
    state.every_image = false;
    state.every_text = false;
    if (hooks.engineOf(state.document)) |style_engine| _ = figuresAsked(style_engine);
    const root = instance_bridge.getNodeBase(state.document) orelse return;
    // A look at many is a walk of the tree, whose styles are read on the way down (`TreeStyleReader.open`), and not each from the root on. No script runs in it.
    var reader: @import("engine.zig").TreeStyleReader = .init(state.allocator);
    defer reader.deinit();
    const walks = images == null or texts == null or touched.items.len > 8;
    const scope = if (walks) reader.open(state.document) else null;
    defer if (scope) |open| open.close();
    if (state.css_interested) {
        if (images) |elements| {
            for (elements) |one| if (one.nodeIn(state.document)) |node| {
                if (one.below) try selectResourcesIn(state, selection, node) else _ = try selectElementResources(state, selection, node);
            };
        } else try selectResourcesIn(state, selection, root);
    }
    if (faces) |set| {
        try font_loading.selectUsedFonts(set, selection, .{ .touched = texts });
        if (state.line_ends.count() != 0) try font_loading.selectLineEnds(set, selection, state);
    } else dropping.all(&state.line_ends);
    if (audits) if (images != null or texts != null) try auditSelection(state);
}

/// Whether this build looks at every element after a selection that looked at some, and fails where one of the others uses an
/// image or a font that was not asked for: Debug, the tests and the bug-finding runner.
const audits = builtin.mode == .debug;

fn auditSelection(state: *State) !void {
    // A large document's selections would cost what they did: a test counts what one reads there.
    if ((@import("../refcount.zig").documentCounts(state.document) orelse return).referencing_nodes > 4096) return;
    if (animated_resources.numbersMove(state.document)) return;
    // (Nor is what this reads what a selection does.)
    const aside: @import("../work_counts.zig").Aside = .begin();
    defer aside.end();
    var selection = ResourceSelection.init(state.allocator);
    defer selection.deinit();
    state.auditing = true;
    defer state.auditing = false;
    if (state.css_interested) try selectResourcesIn(state, &selection, instance_bridge.getNodeBase(state.document) orelse return);
    if (state.fontSet()) |set| try font_loading.selectUsedFonts(set, &selection, .{ .auditing = true });
}

/// The document's font set, with the faces that its sheets say now; null where it has none.
fn documentFaces(state: *State) !?*font_loading.Set {
    if (state.fontSet()) |set| {
        try set.reconcile();
        state.face_rules_moved = false;
        return set;
    }
    if (!state.face_rules_moved) return null;
    state.face_rules_moved = false;
    if (!state.css_interested) return null;
    const Find = struct {
        document: *runtime.Instance,
        found: bool = false,
        pub fn visit(self: *@This(), rule: *@import("rules.zig").Rule, scope: *runtime.Instance) !void {
            if (scope == self.document and rule.data == .font_face and rule.data.font_face.sources != null) self.found = true;
        }
    };
    var find = Find{ .document = state.document };
    try @import("engine.zig").visitFontRules(state.document, &find);
    // A CSS image alone must not allocate a FontFaceSet or promises.
    if (!find.found) return null;
    const set = hooks.fontSetOf(try interfaces.Document.get_fonts(state.document)) orelse return null;
    try set.reconcile();
    return set;
}

/// Whether the element whose styles are looked at is where its images are asked for (Q5's browser-majority image policy differs from font eligibility): asked
/// for the first thing that one of them names, which most never do.
const Shown = struct {
    selection: *ResourceSelection,
    element: *runtime.Instance,
    known: ?bool = null,
    /// What is asked for now has room in the page (Entry.sized).
    sized: bool = false,

    fn is(self: *Shown) Allocator.Error!bool {
        if (self.known) |known| return known;
        const answer = try @import("engine.zig").isCssImageResourceOriginIn(self.selection, self.element);
        self.known = answer;
        return answer;
    }
};

/// Those of `root` and of everything in it that is shown. Below an element that is not displayed nothing has a box, in whatever
/// tree it is, and no browser makes a style there (engine.UpdateWalk.update): to look for a picture is no reason to make one.
/// A page has more of that than of anything else in its menus and its icons, and every look made all of those styles (GitHub
/// #1928).
fn selectResourcesIn(state: *State, selection: *ResourceSelection, root: *NodeBase) Allocator.Error!void {
    var walk: @import("../tree_helpers.zig").ShadowIncludingWalk = .init(root);
    while (walk.next()) |node| {
        if (node.node_type != NodeBase.ELEMENT_NODE or !node.is_connected) continue;
        // The check of a Debug build leaves out what a closed details holds, to which no update goes (engine.updateSubtreeWith): what comes there has its
        // pictures asked for when the details is opened, as in Chrome 160 (GitHub #1578).
        if (audits and state.auditing) if (node.parent_node) |parent| if (details_contents.skips(parent, node)) {
            walk.passOver(node);
            continue;
        };
        // Nobody asks for a picture in what has no box (`Shown`), wherever it is below it: the shadow tree of a host is, and what a
        // slot shows stands beside that. Its styles would be made for this alone (GitHub #1975).
        if (!try selectElementResources(state, selection, node)) walk.passOver(node);
    }
}

fn isInShadowTree(element: *runtime.Instance) bool {
    const node = instance_bridge.getNodeBase(element) orelse return false;
    return @import("../retarget.zig").isShadowRoot(@import("../retarget.zig").rootOf(node));
}

pub fn isElementIn(node: *NodeBase, document: *runtime.Instance) bool {
    return node.node_type == NodeBase.ELEMENT_NODE and node.is_connected and node.documentInstance() == document;
}

/// The images that the styles of the element `node` and of its pseudo-elements use, and the documents that their SVG
/// references name. False where the element has no box and no picture can be asked for below it: it is not displayed, or in
/// no flat tree (it has no style then), or something that it is in is so (`Shown`).
fn selectElementResources(state: *State, selection: *ResourceSelection, node: *NodeBase) Allocator.Error!bool {
    const element: *runtime.Instance = @ptrCast(@alignCast(instance_bridge.getInstance(node) orelse return false));
    var shown: Shown = .{ .selection = selection, .element = element };
    selection.style_reads += 1;
    const style_hold = (try @import("engine.zig").computedStyle(element, null)) orelse return false;
    defer style_hold.release();
    const style = style_hold.style;
    if (style.display().box == .none) return false;
    if (style.display().box != .contents) {
        try selectStyleResources(state, style, &shown);
        try selectSvgReferences(state, element, style, &shown);
    }
    // CSS Pseudo 4: before/after generate a box only for non-normal,
    // non-none content. Their originating display:contents element
    // need not generate its own box for a pseudo-element to exist.
    for ([_][]const u8{ "before", "after" }) |pseudo| {
        // No rule makes it: no box, no image (engine.pseudoMayGenerate).
        if (!@import("engine.zig").pseudoMayGenerate(element, pseudo)) continue;
        // (Whose style nobody makes where its element is not shown.)
        if (!try shown.is()) return false;
        selection.style_reads += 1;
        const generated_hold = (try @import("engine.zig").computedStyle(element, pseudo)) orelse continue;
        defer generated_hold.release();
        const generated = generated_hold.style;
        if (generated.display().box == .none or generated.display().box == .contents) continue;
        const content = generated.get(.content);
        if (content != .content or content.content.items.len == 0) continue;
        try selectStyleResources(state, generated, &shown);
        try selectBoxReferences(state, generated, &shown);
    }
    var pictured = state.pictured.iterator();
    while (pictured.next()) |pseudo| {
        if (!pseudo.isOf(node, element, style)) continue;
        if (!try shown.is()) return false;
        selection.style_reads += 1;
        const own = (try @import("engine.zig").computedStyle(element, @tagName(pseudo))) orelse continue;
        defer own.release();
        if (own.style.display().box == .none) continue;
        try selectStyleResources(state, own.style, &shown);
        try selectBoxReferences(state, own.style, &shown);
    }
    return true;
}

/// The serialized text a background-image value's `resourceUrls()` ranges
/// index; null for a value with no URL in it. Besides plain text, the typed layer
/// list and single typed image (codex row 119's image values) keep that text
/// beside their components, where one of them may name a resource.
pub fn backgroundImageText(value: css.style_values.Value) ?[]const u8 {
    const kept = switch (value) {
        .text => |t| t,
        .layers => |v| v.text,
        .image => |v| v.text,
        else => null,
    };
    return if (kept) |text| text.bytes else null;
}

fn selectStyleResources(state: *State, style: *const css.computed_style.ComputedStyle, shown: *Shown) Allocator.Error!void {
    try fetchStyleImage(state, style.get(.background_image), .no_cors, .include, shown);
    // CSS Shapes 1 §6.1 shape-outside: an <image> is fetched "potentially
    // CORS-enabled", in the Anonymous state - mode "cors", credentials
    // "same-origin" (HTML's CORS settings attribute mapping). Chrome 157,
    // Firefox 160 and Safari 27.2 fetch it whether or not the element floats
    // (service-workers/service-worker/fetch-request-css-images.https.html,
    // wpt.fyi at 2358bd4835: 4/4 each).
    try fetchStyleImage(state, style.get(.shape_outside), .cors, .same_origin, shown);
    // CSS Backgrounds 3 §6.1 border-image-source (all elements), CSS Lists 3
    // §3.2 list-style-image (list items: a display of list-item), and CSS UI
    // 4 §5.1.1 cursor's image alternatives: each an <image> fetched as
    // background-image's is ("fetch a style resource", no-cors). Chrome 157,
    // Firefox 160 and Safari 27.2 fetch all three: query-encoding/
    // utf-8.html?include=css's border-image-source, list-style-image and
    // cursor rows pass in each (wpt.fyi 2358bd4835).
    try fetchStyleImage(state, style.get(.border_image_source), .no_cors, .include, shown);
    if (style.display().list_item) {
        shown.sized = true;
        defer shown.sized = false;
        try fetchStyleImage(state, style.get(.list_style_image), .no_cors, .include, shown);
    }
    const cursor = style.get(.cursor);
    if (cursor == .cursor) for (cursor.cursor.candidates) |candidate| {
        try fetchStyleImage(state, candidate.image, .no_cors, .include, shown);
    };
    const content = style.get(.content);
    if (content == .content) {
        shown.sized = true;
        defer shown.sized = false;
        // Content 3: the optional slash-delimited alternative is text for
        // accessibility, not part of the visual replacement sequence.
        const visual_end = content.content.alternate orelse content.content.items.len;
        for (content.content.items[0..visual_end]) |item| {
            if (item.kind != .image) continue;
            // An image-set() has one candidate asked for.
            if (item.image) |image| {
                try fetchStyleImage(state, image, .no_cors, .include, shown);
                continue;
            }
            for (item.resource_urls) |occurrence| {
                if (isSimpleImageOccurrence(item.text, occurrence.range)) try fetchImage(state, occurrence, shown);
            }
        }
    }
}

/// SVG 2 §16.1.7.2 "Fetching the document" for the url() references the
/// used values of SVG's and CSS Masking's resource properties make: a
/// reference to another document fetches that document (once per document
/// URL: the fragment names an element in it, svg_resources.Cache). A
/// same-document reference (CSS Values 4 §4.5.1.1: fragment-only; SVG 2
/// §16.1.7.1: equal but for the fragment) fetches nothing.
///
/// fill, stroke and the markers paint SVG shapes, so only an SVG element's
/// values are read; clip-path, filter and mask-image apply to every element
/// with a box (CSS Masking 1, Filter Effects 1).
///
/// The request is the potentially CORS-enabled one both specifications ask
/// for - SVG 2 §16.1.7.2's "anonymous" state for a style property or
/// presentation attribute, CSS Masking 1 §"Security"'s "Anonymous" mode -
/// so mode "cors", credentials "same-origin".
///
/// Golden rule 2, by mechanism (wpt.fyi 24ddf405a0, referrer-policy/
/// css-integration/svg/*): FETCHING has the Chrome 157 + Firefox 160
/// majority - both fetch every reference (Chrome passes external-stylesheet
/// and processing-instruction 9/9, Firefox all five files); Safari 27.2
/// fetches only mask-image. For the REFERRER Chrome and Firefox split -
/// Chrome sends the document's full URL for inline, internal and
/// presentation-attribute values, Firefox the document's policy applied -
/// and Safari, fetching nothing else, does not count: so the spec decides,
/// CSS Values 4 §4.5.4 step 6 - the sheet's URL (the style resource base
/// URL) for a value a sheet declared, else the client's referrer under the
/// document's policy - which is Firefox's behaviour (the integrator,
/// 2026-11-12). The source of each value carries both
/// (css.style_values.ResourceSource).
fn selectSvgReferences(state: *State, element: *runtime.Instance, style: *const css.computed_style.ComputedStyle, shown: *Shown) Allocator.Error!void {
    const data = element_data.of(element) orelse return;
    const is_svg = std.mem.eql(u8, data.namespaceSlice() orelse "", svg_resources.svg_namespace);
    const shape_properties = [_]css.properties.Longhand{ .fill, .stroke, .marker_start, .marker_mid, .marker_end };
    if (is_svg) for (shape_properties) |property| {
        for (style.get(property).resourceUrls()) |occurrence| try fetchSvgDocument(state, occurrence, shown);
    };
    try selectBoxReferences(state, style, shown);
}

/// `selectSvgReferences`' part for the properties that any box has, a
/// pseudo-element's too: an icon that a page makes with a mask on a ::before
/// was never asked for (GitHub #1412). Chrome 160 asks for a pseudo-element's
/// mask and leaves out the document that its clip path, its filter or its mask's
/// element is in; Firefox 162 asks for each, as the properties apply to it.
fn selectBoxReferences(state: *State, style: *const css.computed_style.ComputedStyle, shown: *Shown) Allocator.Error!void {
    const box_properties = [_]css.properties.Longhand{ .clip_path, .filter, .mask_image };
    for (box_properties) |property| {
        const value = style.get(property);
        for (value.resourceUrls()) |occurrence| {
            if (property == .mask_image) {
                // A mask layer's <image> is fetched as one, only where it
                // stands alone (as background-image's: image-set() and the
                // like pick their candidate first); a url() naming an
                // element - with a fragment - is a <mask-source>, its
                // document fetched (CSS Masking 1 §6.1).
                const text = backgroundImageText(value) orelse continue;
                if (!isSimpleImageOccurrence(text, occurrence.range)) continue;
                if (std.mem.indexOfScalar(u8, occurrence.url, '#') == null) {
                    try fetchImageWith(state, occurrence, .cors, .same_origin, shown);
                    continue;
                }
            }
            try fetchSvgDocument(state, occurrence, shown);
        }
    }
}

/// Filter Effects 1 §15.13 feImage: an `href` naming an image in another
/// document is fetched for the element's node document, through this
/// document's cache of style resources (a request equal to one already made
/// is not made again; the document's teardown cancels it). `href` is
/// encoding-parsed against the node document (its base URL and character
/// encoding: Blink's Document::CompleteURL). A reference to this document -
/// a fragment naming one of its elements - fetches nothing (SVG 2
/// §16.1.7.1). `cors` is the crossorigin attribute's value (a CORS settings
/// attribute, Filter Effects 1 §15.13): none is no-cors.
///
/// Golden rule 2 (wpt.fyi 2358bd4835, query-encoding/*.html?include=svg,
/// "SVG <feImage>"): Chrome 157 and Firefox 160 fetch it, whether or not the
/// filter is ever painted; Safari 27.2 times out. Blink's
/// SVGFEImageElement::BuildPendingResource fetches on insertion and on an
/// href change when the href names no element of this document
/// (third_party/blink/renderer/core/svg/svg_fe_image_element.cc, read at
/// 157.0.8103.78), and dispatches no load or error event; WebKit's
/// SVGFEImageElement dispatches none either. Reached through
/// `fetchFeImageReference`.
pub fn fetchReferencedImage(element: *runtime.Instance, href: []const u8, cors: ?[]const u8) Allocator.Error!void {
    const node = instance_bridge.getNodeBase(element) orelse return;
    if (!node.is_connected) return;
    const document = nodeDocument(node, element) orelse return;
    if (!document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return;
    const url = (try @import("../encoding_parse.zig").encodingParseAndSerialize(element, href)) orelse return;
    defer element.ctx.allocator.free(url);
    if (document.ctx.documentUrl()) |document_url| {
        if (svg_resources.sameDocument(url, document_url)) return;
    }
    const style_engine = hooks.engineOf(document) orelse return;
    const state = try style_engine.ensureResourceState(document);
    const key = referencedKey(url, cors);
    const entry = (try state.cache.toStart(key)) orelse return;
    entry.start(document, .image) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {}, // A failed request stays failed in this document's cache.
    };
}

fn referencedKey(url: []const u8, cors: ?[]const u8) RequestKey {
    var key: RequestKey = .{ .url = url };
    switch (@import("available_images.zig").CorsSetting.fromAttribute(cors)) {
        .none => {},
        .anonymous => {
            key.mode = .cors;
            key.credentials = .same_origin;
        },
        .use_credentials => key.mode = .cors,
    }
    return key;
}

/// What `fetchReferencedImage` brought for `element`, an feImage, if it is there. BORROWED: its document's.
pub fn referencedImage(element: *runtime.Instance) Allocator.Error!?Fetched {
    const node = instance_bridge.getNodeBase(element) orelse return null;
    const document = nodeDocument(node, element) orelse return null;
    const state = (hooks.engineOf(document) orelse return null).resourceState() orelse return null;
    const url = (try @import("../encoding_parse.zig").encodingParseAndSerialize(element, svg_resources.href(element) orelse return null)) orelse return null;
    defer element.ctx.allocator.free(url);
    const data = element_data.of(element) orelse return null;
    const entry = state.cache.entries.get(referencedKey(url, if (data.findAttribute(null, "crossorigin")) |attribute| attribute.value else null)) orelse return null;
    return .{ .size = entry.size orelse return null, .encoded = entry.encoded orelse return null };
}

/// A picture that is there: its size, and its file.
pub const Fetched = struct { size: available_images.Size, encoded: *available_images.Encoded };

/// An feImage element's href (href over xlink:href, SVG 2 §16.1.2) with its
/// crossorigin attribute, fetched by `fetchReferencedImage`: from the
/// insertion steps above and the element's own attribute change steps.
pub fn fetchFeImageReference(element: *runtime.Instance) void {
    const href = svg_resources.href(element) orelse return;
    const data = element_data.of(element) orelse return;
    const cors = if (data.findAttribute(null, "crossorigin")) |attribute| attribute.value else null;
    fetchReferencedImage(element, href, cors) catch {};
}

/// SVG 2 §16.1.7.2 for one reference: the document it names, through the
/// document's cache of SVG resource documents.
fn fetchSvgDocument(state: *State, occurrence: css.style_values.ResourceUrl, shown: *Shown) Allocator.Error!void {
    if (!occurrence.valid or occurrence.local_fragment or !try shown.is()) return;
    if (state.document.ctx.documentUrl()) |document_url| {
        if (svg_resources.sameDocument(occurrence.url, document_url)) return;
    }
    const key = documentKey(occurrence);
    if (state.auditing and state.svg.find(key) == null) invariant.fail(@src(), "a style names a document that was not asked for: its element was not touched");
    // A request that could not start stays failed in the cache.
    _ = try state.svg.getOrStart(state.document, key);
}

/// The request of the document that `occurrence` names an element of. It borrows its texts.
fn documentKey(occurrence: css.style_values.ResourceUrl) RequestKey {
    const source = occurrence.source;
    var key: RequestKey = .{
        .url = occurrence.url,
        .referrer = if (source) |s| s.referrer else null,
        .referrer_policy = if (source) |s| fetch.internal.policy_container.parseReferrerPolicyHeader(s.referrer_policy) else .empty,
        .destination = .image,
        .mode = .cors,
        .credentials = .same_origin,
        .origin_clean = if (source) |s| s.origin_clean else true,
    };
    applyModifiers(&key, occurrence.modifiers);
    return key;
}

/// The element of another document that `occurrence` names in a style of `document`, if that is there. BORROWED: `document`'s.
pub fn elementOf(document: *runtime.Instance, occurrence: *const css.style_values.ResourceUrl, kind: svg_resources.TargetKind) ?*runtime.Instance {
    const url = occurrence.url;
    const resource = documentOf(document, occurrence) orelse return null;
    return resource.lookup(url[(std.mem.indexOfScalar(u8, url, '#') orelse return null) + 1 ..], kind);
}

/// The other document that `occurrence` names an element of, if it is there.
pub fn documentOf(document: *runtime.Instance, occurrence: *const css.style_values.ResourceUrl) ?*const svg_resources.Resource {
    if (!occurrence.valid or occurrence.local_fragment) return null;
    const state = (hooks.engineOf(document) orelse return null).resourceState() orelse return null;
    const resource = state.svg.find(documentKey(occurrence.*)) orelse return null;
    return if (resource.status == .complete) resource else null;
}

fn fetchImage(state: *State, occurrence: css.style_values.ResourceUrl, shown: *Shown) Allocator.Error!void {
    return fetchImageWith(state, occurrence, .no_cors, .include, shown);
}

/// The images an <image> value (or a layer list of them) names, each
/// fetched in `mode` with `credentials`: a url() standing alone, and the
/// chosen candidate of each image-set() (`fetchChosenCandidates`).
fn fetchStyleImage(state: *State, value: css.style_values.Value, mode: fetch.internal.RequestMode, credentials: fetch.internal.CredentialsMode, shown: *Shown) Allocator.Error!void {
    if (backgroundImageText(value)) |text| for (value.resourceUrls()) |occurrence| {
        if (isSimpleImageOccurrence(text, occurrence.range)) try fetchImageWith(state, occurrence, mode, credentials, shown);
    };
    try fetchChosenCandidates(state, value, mode, credentials, shown);
}

/// CSS Images 4 §2.4: an image-set() "represents" the one image its
/// selection steps choose - for the document's device pixel ratio
/// (Media Queries' resolution), skipping a type() the platform cannot
/// decode - so that candidate alone is fetched, never every candidate
/// (css.image_values.select: Blink's and WebKit's scale choice). A chosen
/// candidate that is itself an image-set() selects again.
fn fetchChosenCandidates(state: *State, value: css.style_values.Value, mode: fetch.internal.RequestMode, credentials: fetch.internal.CredentialsMode, shown: *Shown) Allocator.Error!void {
    switch (value) {
        .layers => |layers| for (layers.items) |item| try fetchChosenCandidates(state, item, mode, credentials, shown),
        .image => |image| switch (image.data) {
            .image_set => |set| if (chosenOf(state.document, &set)) |chosen| try fetchStyleImage(state, chosen.image, mode, credentials, shown),
            else => {},
        },
        else => {},
    }
}

/// The candidate of `set` that `document` shows.
pub fn chosenOf(document: *runtime.Instance, set: *const css.image_values.Set) ?*const css.image_values.Candidate {
    const scale = hooks.mediaValues(document).resolution;
    if (!(std.math.isFinite(scale) and scale > 0)) return null;
    return &set.candidates[css.image_values.select(set.candidates, scale, platform_image_types) orelse return null];
}

/// CSS Images 4 §2.4 step 1: a candidate whose type() names a format the
/// platform cannot decode is skipped - the platform's own answer, as
/// HTML's <source type> check (HTMLImageElement's sourceTypeSupported).
const platform_image_types: css.image_values.TypeSupport = .{ .context = &platform_image_types_tag, .supports = platformSupportsImageType };
const platform_image_types_tag: u8 = 0;

fn platformSupportsImageType(_: *const anyopaque, mime: []const u8) bool {
    if (comptime platform.capabilities.image_decoding == .unsupported) return false;
    const essence = std.mem.trim(u8, mime[0 .. std.mem.indexOfScalar(u8, mime, ';') orelse mime.len], " \t\n\r\x0c");
    var lower_buffer: [128]u8 = undefined;
    if (essence.len == 0 or essence.len > lower_buffer.len) return false;
    return platform.imageMimeTypeSupported(.from(std.ascii.lowerString(&lower_buffer, essence)));
}

/// CSS Values 4 §4.5.4 "fetch a style resource" for an image, in `mode`
/// with `credentials` (step 4: "no-cors" takes "include").
fn fetchImageWith(state: *State, occurrence: css.style_values.ResourceUrl, mode: fetch.internal.RequestMode, credentials: fetch.internal.CredentialsMode, shown: *Shown) Allocator.Error!void {
    if (!occurrence.valid or occurrence.local_fragment or !try shown.is()) return;
    const key = imageKey(occurrence, mode, credentials);
    const entry = (try state.cache.toStart(key)) orelse {
        // (Something else has it as its background, say, for which the load waited only where its bytes are not in its address.)
        if (shown.sized) if (state.cache.entries.get(key)) |asked| if (asked.status == .pending) asked.delay.beginFor(state.document);
        return;
    };
    if (state.auditing) invariant.fail(@src(), "a style uses an image that was not asked for: its element was not touched");
    entry.sized = shown.sized;
    entry.start(state.document, .css) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => {}, // A failed request stays failed in this document's cache.
    };
}

/// The request of the image that `occurrence` names. It borrows its texts.
fn imageKey(occurrence: css.style_values.ResourceUrl, mode: fetch.internal.RequestMode, credentials: fetch.internal.CredentialsMode) RequestKey {
    const source = occurrence.source;
    // CSS Values 4 §4.5.4 steps 2–8. Step 1's resolution is already in
    // the parsed occurrence: never resolve against a later document base.
    var key: RequestKey = .{
        .url = occurrence.url,
        .referrer = if (source) |s| s.referrer else null,
        .referrer_policy = if (source) |s| fetch.internal.policy_container.parseReferrerPolicyHeader(s.referrer_policy) else .empty,
        .mode = mode,
        .credentials = credentials,
        .origin_clean = if (source) |s| s.origin_clean else true,
    };
    // Step 5: the url()'s request modifier steps.
    applyModifiers(&key, occurrence.modifiers);
    return key;
}

/// How large the picture is that `occurrence` names, in the `content` of a pseudo-element of `state`'s document or as the marker of a list item (generated_pictures.
/// zig). Null while it is not there: the layout is told of `reader`, the pseudo-element's number (dom.layout_source.idOf), when it comes. That may be before the rendering
/// step that asks for it (`fetchImageWith`), which a layout does not: script reads a page behind what it wrote.
pub fn sizeOfPicture(state: *State, occurrence: css.style_values.ResourceUrl, reader: u64) Allocator.Error!?available_images.Size {
    if (!occurrence.valid or occurrence.local_fragment) return null;
    return sizeOfRequested(state, imageKey(occurrence, .no_cors, .include), reader);
}

/// The same of the picture that is the shape of a float.
pub fn sizeOfShape(state: *State, occurrence: css.style_values.ResourceUrl, reader: u64) Allocator.Error!?available_images.Size {
    if (!occurrence.valid or occurrence.local_fragment) return null;
    return sizeOfRequested(state, imageKey(occurrence, .cors, .same_origin), reader);
}

fn sizeOfRequested(state: *State, key: RequestKey, reader: u64) Allocator.Error!?available_images.Size {
    const cached = try state.cache.getOrPut(key);
    const entry = cached.entry;
    if (!cached.found_existing) entry.status = .wanted;
    if (entry.size) |size| return size;
    if (entry.status == .wanted or entry.status == .pending) try entry.waiting.put(state.allocator, reader, {});
    return null;
}

/// The image that `occurrence` names in a style of `document`, if it is there. BORROWED: the document's.
pub fn pictureOf(document: *runtime.Instance, occurrence: css.style_values.ResourceUrl) ?Fetched {
    if (!occurrence.valid or occurrence.local_fragment) return null;
    // (What the rules of a page put around it on paper is a document of its own: `askForPaper`.)
    if (@import("engine.zig").placeOf(document)) |place| if (place.is_printed and place.page != document) return pictureOf(place.page, occurrence);
    const state = (hooks.engineOf(document) orelse return null).resourceState() orelse return null;
    // (As a background asks for it, or as a mask does.)
    const entry = state.cache.entries.get(imageKey(occurrence, .no_cors, .include)) orelse state.cache.entries.get(imageKey(occurrence, .cors, .same_origin)) orelse return null;
    return .{ .size = entry.size orelse return null, .encoded = entry.encoded orelse return null };
}

pub const Cache = struct {
    allocator: Allocator,
    entries: std.HashMapUnmanaged(RequestKey, *Entry, KeyContext, 80) = .empty,

    pub fn init(allocator: Allocator) Cache {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Cache) void {
        var entries = self.entries.valueIterator();
        while (entries.next()) |entry| entry.*.deinit(self.allocator);
        self.entries.deinit(self.allocator);
    }

    pub fn count(self: *const Cache) usize {
        return self.entries.count();
    }

    /// The entry of `key` for the caller to start; null where somebody did. Both pending and completed entries are reusable.
    pub fn toStart(self: *Cache, key: RequestKey) Allocator.Error!?*Entry {
        const cached = try self.getOrPut(key);
        if (cached.found_existing and cached.entry.status != .wanted) return null;
        cached.entry.status = .pending;
        return cached.entry;
    }

    /// The entry of `key`, a new one where there was none.
    pub fn getOrPut(self: *Cache, key: RequestKey) Allocator.Error!struct { entry: *Entry, found_existing: bool } {
        if (self.entries.get(key)) |entry| return .{ .entry = entry, .found_existing = true };
        const entry = try self.allocator.create(Entry);
        errdefer self.allocator.destroy(entry);
        entry.* = .{ .key = try key.clone(self.allocator) };
        errdefer entry.key.deinit(self.allocator);
        try self.entries.putNoClobber(self.allocator, entry.key, entry);
        return .{ .entry = entry, .found_existing = false };
    }
};
