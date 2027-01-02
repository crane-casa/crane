//! CSS Fonts 4 §4 descriptors and CSS Font Loading 3's shared font state.
//! Descriptor parsing is independent of a FontFace wrapper or stylesheet;
//! both owners call this helper through their generated interfaces/hooks.

const std = @import("std");
const css = @import("css");
const font_languages = @import("font_languages.zig");
const Allocator = std.mem.Allocator;
const ResourceSelection = @import("engine.zig").ResourceSelection;
const Stream = css.properties.Stream;
const values = css.style_values;
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const fetch = @import("fetch");
const hooks = @import("hooks.zig");
const document_activity = @import("../document_activity.zig");
const window_documents = @import("../window_documents.zig");
const Rule = @import("rules.zig").Rule;
const invariant = @import("invariant");
const NodeBase = @import("../node_base.zig").NodeBase;
const ShadowIncludingWalk = @import("../tree_helpers.zig").ShadowIncludingWalk;

/// Q7's approved interim: resolving state is owned only while pending.
/// Once settled, the owner keeps the promise through a collector-traced
/// edge. Pending reactions that reach the owner can retain it until its
/// realm ends; a traced-capability engine operation is a recorded follow-up.
///
/// Nobody can tell a promise that is made when it is first read, as far as its owner
/// is by then, from one that was made with its owner. So it is made then: of most
/// owners nobody asks for it, and a page without a script has no context to make
/// it in (GitHub #1981).
pub const OwnerPromise = struct {
    capability: ?engine.PromiseCapability = null,
    /// There is a promise.
    initialized: bool = false,
    /// It is fulfilled, or will be as it is made.
    fulfilled: bool = false,
    slot: engine.TracedSlot,

    pub fn ensure(self: *OwnerPromise, owner: *runtime.Instance) !void {
        if (self.initialized) return;
        self.capability = try engine.createPromise(owner.ctx);
        self.initialized = true;
    }

    pub fn get(self: *OwnerPromise, owner: *runtime.Instance) !engine.Owned {
        try self.ensure(owner);
        if (self.capability) |capability| return engine.retainValue(owner.ctx, capability.promiseValue().?);
        return engine.tracedValue(owner, self.slot) orelse error.InvalidStateError;
    }

    /// `get` of a promise that its owner itself fulfills, with itself (`fulfill`).
    pub fn getOwn(self: *OwnerPromise, owner: *runtime.Instance) !engine.Owned {
        if (!self.initialized and self.fulfilled) try self.settle(owner, .{ .instance = owner }, false);
        return self.get(owner);
    }

    /// Fulfill it with its owner: now, or as it is made (`getOwn`).
    pub fn fulfill(self: *OwnerPromise, owner: *runtime.Instance) !void {
        if (self.initialized) return self.settle(owner, .{ .instance = owner }, false);
        self.fulfilled = true;
    }

    pub fn settle(self: *OwnerPromise, owner: *runtime.Instance, value: runtime.JSValue, rejected: bool) !void {
        try self.ensure(owner);
        const capability = if (self.capability) |*pending| pending else return;
        if (rejected) try engine.rejectPromise(capability, value) else try engine.resolvePromise(capability, value);
        self.fulfilled = !rejected;
        self.abandon(owner);
    }

    /// Realm/document destruction discards resolving state without changing
    /// the promise's identity or running an author reaction.
    pub fn abandon(self: *OwnerPromise, owner: *runtime.Instance) void {
        if (self.capability) |*capability| {
            // A promise the owner could not keep from its wrapper stays held
            // by its capability until the owner's end (lane traceerr1).
            engine.traceValueChecked(owner, capability.promiseValue().?, self.slot) catch return;
            engine.releasePromiseCapability(capability);
            self.capability = null;
        }
    }

    pub fn deinit(self: *OwnerPromise, owner: *runtime.Instance, owner_live: bool) void {
        if (self.capability) |*capability| engine.releasePromiseCapability(capability);
        if (self.initialized and owner_live) engine.forgetTracedChild(owner, self.slot);
        self.capability = null;
        self.initialized = false;
    }
};

/// A font that has been loaded: what it says of itself, and what a text in it is measured with. The faces of one source have one, and what a layout was given of
/// it holds it too (layout_fonts.zig). All of one agent.
pub const LoadedFont = struct {
    allocator: Allocator,
    refs: usize = 1,
    metrics: platform.FontMetrics,
    letters: ?*platform.FontLetters,
    /// Which letters of ASCII it has, by their numbers.
    ascii: u128 = std.math.maxInt(u128),
    /// Those of the features that some style asks for (`lettersWith`), each by them.
    featured: std.ArrayList(Featured) = .empty,
    /// The bytes that it was read from, and which face of them, OWNED: what a picture of the page draws its letters from.
    file: []const u8,
    name: []const u8,
    /// Which font of the platform's own it is, by the name that a rule's `local()` has for it, OWNED; "" for one of the page's.
    local_name: []const u8 = "",
    /// Those as one face of OpenType, once a picture asked for it (`fileOf`).
    open_type: ?[]const u8 = null,
    /// Which font it is, for who keeps its letters: made with `open_type`.
    key: u64 = 0,

    const Featured = struct { features: []const platform.FontFeature, letters: ?*platform.FontLetters };
    /// (A page has two or three such texts in a font, and one that shows what a font can do has one for each of its features: the largest have some ninety. What asks for one more gets the font's own letters.)
    const most_featured = 128;

    /// Whether it has rules of their own for `language`, a tag of OpenType's.
    pub fn knows(self: *const LoadedFont, language: u32) bool {
        const letters = self.letters orelse return false;
        return std.mem.indexOfScalar(u32, letters.languages, language) != null;
    }

    /// The letters that the font has for a style with `features` (font_features.zig). The file is read again for each such list, once.
    pub fn lettersWith(self: *LoadedFont, features: []const platform.FontFeature) Allocator.Error!?*platform.FontLetters {
        if (features.len == 0 or platform.capabilities.font_decoding == .unsupported) return self.letters;
        next: for (self.featured.items) |*known| {
            if (known.features.len != features.len) continue;
            for (known.features, features) |a, b| if (!std.meta.eql(a, b)) continue :next;
            return known.letters;
        }
        if (self.featured.items.len == most_featured) return self.letters;
        try self.featured.ensureUnusedCapacity(self.allocator, 1);
        const own = try self.allocator.dupe(platform.FontFeature, features);
        errdefer self.allocator.free(own);
        var limits = font_limits;
        limits.features = own.ptr;
        limits.feature_count = @intCast(own.len);
        var decoded = platform.decodeFont(self.allocator, .from(self.file), .from(self.name), limits) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // (It was read before.)
            else => return self.letters,
        };
        defer decoded.deinit(self.allocator);
        const letters = decoded.takeLetters();
        self.featured.appendAssumeCapacity(.{ .features = own, .letters = letters });
        return letters;
    }

    fn make(allocator: Allocator, decoded: *platform.DecodedFont, bytes: []const u8, name: []const u8) Allocator.Error!*LoadedFont {
        const file = try allocator.dupe(u8, bytes);
        errdefer allocator.free(file);
        const own_name = try allocator.dupe(u8, name);
        errdefer allocator.free(own_name);
        const self = try allocator.create(LoadedFont);
        self.* = .{ .allocator = allocator, .metrics = decoded.metrics, .letters = decoded.takeLetters(), .file = file, .name = own_name };
        for (0..0x80) |letter| if (!self.has(@intCast(letter))) {
            self.ascii &= ~(@as(u128, 1) << @intCast(letter));
        };
        return self;
    }

    /// Whether it shows `letter`: with a glyph of its own, or with one that says the same. A space of another width is as wide as its name says, and a hyphen is a hyphen: no
    /// browser looks for another font for a hyphen of another name; for a space of another width Firefox 162 and Safari 27.3 do, and Chrome 160 does not. One that nothing is known
    /// of has everything.
    fn has(self: *const LoadedFont, letter: u21) bool {
        const letters = self.letters orelse return true;
        const advances = letters.at(.{}) catch return true;
        if (advances.of(letter) != null) return true;
        return switch (letter) {
            0xA0, 0x2000...0x200A, 0x202F, 0x205F => advances.of(' ') != null,
            0x2010, 0x2011 => advances.of('-') != null or advances.of(0x2010) != null,
            else => false,
        };
    }

    pub fn retain(self: *LoadedFont) *LoadedFont {
        self.refs += 1;
        return self;
    }

    pub fn release(self: *LoadedFont) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        if (self.letters) |letters| letters.deinit();
        for (self.featured.items) |*known| {
            if (known.letters) |letters| letters.deinit();
            self.allocator.free(known.features);
        }
        self.featured.deinit(self.allocator);
        if (self.open_type) |data| self.allocator.free(data);
        self.allocator.free(self.file);
        self.allocator.free(self.name);
        self.allocator.free(self.local_name);
        self.allocator.destroy(self);
    }

    fn share(font: ?*LoadedFont) ?*LoadedFont {
        return if (font) |its| its.retain() else null;
    }
};

/// `font`'s file, for who draws its letters (LayoutSource.fontFile); it stands as long as the font does.
pub fn fileOf(font: *LoadedFont, out: *platform.FontFile) bool {
    if (platform.capabilities.font_decoding == .unsupported) return false;
    if (font.open_type == null) {
        font.open_type = (platform.openTypeFont(font.allocator, .from(font.file), .from(font.name), font_limits) catch return false).slice();
        font.key = std.hash.Wyhash.hash(font.name.len, font.file) | 1 << 63;
    }
    out.* = .{ .data = font.open_type.?, .key = font.key };
    return true;
}

/// Shared state reached only through the FontFace owner's hook. Its owner
/// pointer is a back link; loading owns an explicit pending-activity hold.
pub const Face = struct {
    owner: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,
    allocator: Allocator,
    descriptors: FontRule,
    /// The connection owns a native rule reference. The rule's reverse
    /// notification is weak; descriptors are also kept as an independent
    /// snapshot so disconnecting needs no allocation (Font Loading §2.3).
    css_rule: ?*Rule = null,
    status: enum { unloaded, loading, loaded, failure } = .unloaded,
    failure: ?Failure = null,
    loaded: OwnerPromise = .{ .slot = .{ .name = "FontFace:loaded" } },
    load: ?*FaceLoad = null,
    binary: bool = false,
    retired: bool = false,
    /// The font that it loaded.
    font: ?*LoadedFont = null,
    /// The letters of texts that wait for it, until it is there, where the page has others that nobody asked for.
    awaited: std.AutoArrayHashMapUnmanaged(u21, void) = .empty,
    memberships: std.ArrayList(InstanceLink) = .empty,

    pub const Failure = enum { syntax, network };

    pub fn init(owner: *runtime.Instance) Face {
        return .{ .owner = owner, .generation = runtime.SlabAllocator.generationOf(owner), .realm = owner.ctx, .allocator = owner.ctx.allocator, .descriptors = .{ .block = Block.init(owner.ctx.allocator) } };
    }

    pub fn ownerLive(self: *const Face) bool {
        return self.realm.hasEngine() and runtime.SlabAllocator.generationOf(self.owner) == self.generation;
    }

    pub fn deinit(self: *Face) void {
        self.releaseConnection();
        if (self.load) |load| {
            self.load = null;
            load.destroy();
        }
        self.loaded.deinit(self.owner, self.ownerLive());
        if (self.font) |font| font.release();
        self.font = null;
        self.awaited.deinit(self.allocator);
        self.memberships.deinit(self.allocator);
        self.descriptors.deinit();
    }

    /// The realm that made it ends, or the document that its window had: it loads no more.
    pub fn discard(self: *Face) void {
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        self.retired = true;
        for (self.memberships.items) |link| if (link.isLive()) {
            const set = hooks.fontSetOf(link.instance) orelse continue;
            set.forgetDescribed();
            // (A set of the same realm ends with it.)
            if (!self.isGone() or set.realm == self.realm) continue;
            set.othersMayBeNeeded(self);
            set.fontsMoved(self, self.getDescriptor("font-family"), 0);
        };
        if (self.load) |load| load.cancel();
        if (self.ownerLive()) self.loaded.abandon(self.owner);
    }

    /// Where it stands on its timeline (CSS Fonts 4 3.2), as `font-display` says it (4.9). `swap` has a block period of "100ms or less", which is none here.
    fn period(self: *const Face) FontPeriod {
        const waited: Waited = if (self.load) |load| load.waited else .never;
        const display = std.meta.stringToEnum(enum { auto, block, swap, fallback, optional }, self.getDescriptor("font-display")) orelse .auto;
        return switch (display) {
            .auto, .block => if (waited.isUnder(.long)) .block else .swap,
            .swap => .swap,
            .fallback => if (waited.isUnder(.short)) .block else if (waited.isUnder(.over)) .swap else .failure,
            .optional => if (waited.isUnder(.short)) .block else .failure,
        };
    }

    /// No text has it, now and later: its file could not be had, or its failure period is there and the file is not ("it's marked as a failed load, causing normal
    /// font fallback", CSS Fonts 4 3.2). A script is told the second when the file has come, as in Firefox: until then another `font-display` may still wait for it.
    fn isOut(self: *const Face) bool {
        return self.status == .failure or self.status == .loading and self.period() == .failure;
    }

    /// Whether the texts that need it are not seen yet: it is in its block period.
    pub fn isWaitedFor(self: *const Face) bool {
        return self.status == .loading and !self.retired and !self.binary and self.period() == .block;
    }

    /// Whether a text that needs it says something new: nobody asked for the file, or only a script did, and no period has begun.
    fn isNewToTexts(self: *const Face) bool {
        if (self.binary) return false;
        return switch (self.status) {
            .unloaded => true,
            .loading => if (self.load) |load| load.waited == .never else false,
            .loaded, .failure => false,
        };
    }

    /// A text needs it: "the user agent first attempts to use" it (CSS Fonts 4 3.2), and its periods begin. (A script's `load()` is no use: a page that loads its
    /// font and shows its texts in it only then has it whenever it comes, in Chrome 160; Firefox 162 and Safari 27.3 count from the `load()`.)
    ///
    /// The text is about to be measured or drawn, so what can be had with no wait is had now: a file that the document has or that may be kept from the page before, or an address
    /// that is its data. The font is there for this text then, in Chrome 160, Firefox 162 and Safari 27.3 alike, and `status` says so. Script hears of it in a task, as of any other.
    fn neededByText(self: *Face) !void {
        if (try self.begin()) |load| load.tryAtOnce();
        const load = self.load orelse return;
        if (self.status != .loading or !self.isNewToTexts()) return;
        load.beginPeriods();
        if (load.font == null) return;
        self.status = .loaded;
        self.font = LoadedFont.share(load.font);
        self.notifySets();
        self.fontsMoved(null);
    }

    /// No set has more of it than its place: it had no font yet when it was discarded. One that has its font keeps it for as long as a set has the face, in whatever
    /// frame of the page a script made it (askable of any browser: a text stays in the font when the frame is removed, and when it shows another page, in Chrome 160,
    /// Firefox 162 and Safari 27.3).
    fn isGone(self: *const Face) bool {
        return self.retired and self.font == null;
    }

    /// Realm destruction ends the shared transport before any client's
    /// pending keep. Ordinary discard still cancels only this face.
    pub fn discardForRealm(self: *Face) void {
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        if (self.load) |load| if (load.resource) |resource| resource.cancel();
        self.discard();
    }

    pub fn markAbort(self: *Face, document: *runtime.Instance) bool {
        const load = self.load orelse return false;
        if (!load.kept or load.document != document or runtime.SlabAllocator.generationOf(document) != load.document_generation) return false;
        load.abort_marked = true;
        return true;
    }

    pub fn abortMarked(self: *Face, document: *runtime.Instance) void {
        const load = self.load orelse return;
        if (!load.abort_marked or load.document != document) return;
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        if (load.resource) |resource| resource.cancel();
        load.cancel();
        if (self.ownerLive()) self.loaded.abandon(self.owner);
    }

    pub fn emptyDescriptor(self: *Face, comptime name: []const u8) !void {
        _ = try setCanonicalDescriptor(&self.descriptors.block, name, try self.allocator.dupe(u8, ""));
    }

    pub fn getDescriptor(self: *const Face, comptime name: []const u8) []const u8 {
        if (descriptorIndex(&self.descriptors.block, name) != null) return descriptorValue(&self.descriptors.block, name);
        return descriptorDefault(name);
    }

    pub fn setDescriptorValue(self: *Face, comptime kind: Descriptor, comptime name: []const u8, text: []const u8) !void {
        // Font Loading 3 §2: a rejected setter leaves its old value intact.
        const parsed = if (kind == .family) try apiFamily(self.allocator, text) else (try parseDescriptor(self.allocator, kind, text)) orelse return error.SyntaxError;
        if (self.css_rule) |rule| {
            defer self.allocator.free(parsed);
            if (try rule.data.font_face.setProperty(.{ .allocator = rule.allocator }, name, parsed, "")) {
                if (rule.sheet()) |sheet| sheet.changed();
            }
        } else {
            // (The family that it is of no more.)
            const was: ?[]u8 = if (kind == .family) try self.allocator.dupe(u8, self.getDescriptor("font-family")) else null;
            defer if (was) |family| self.allocator.free(family);
            if (try setCanonicalDescriptor(&self.descriptors.block, name, parsed)) self.descriptorsChanged(was);
        }
    }

    /// Font Loading 3 §2.3: an active rule creates one corresponding face
    /// per document font source. Complete every allocation before linking.
    pub fn connect(self: *Face, rule: *Rule) Allocator.Error!void {
        std.debug.assert(self.css_rule == null and rule.data == .font_face);
        var snapshot = try rule.data.font_face.clone(self.allocator);
        errdefer snapshot.deinit();
        try rule.data.font_face.connections.ensureUnusedCapacity(rule.allocator, 1);
        self.descriptors.deinit();
        self.descriptors = snapshot;
        rule.ref();
        self.css_rule = rule;
        rule.data.font_face.disconnect_face = Face.disconnect;
        rule.data.font_face.connections.appendAssumeCapacity(InstanceLink.to(self.owner));
    }

    fn releaseConnection(self: *Face) void {
        const rule = self.css_rule orelse return;
        self.css_rule = null;
        for (rule.data.font_face.connections.items, 0..) |link, index| {
            if (link.instance == self.owner and link.generation == self.generation) {
                _ = rule.data.font_face.connections.swapRemove(index);
                break;
            }
        }
        rule.unref();
    }

    /// Removal/src replacement permanently severs CSS ownership; a retained
    /// face keeps its descriptors, status promise and any in-flight source.
    fn disconnect(self: *Face) void {
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        self.releaseConnection();
        var index: usize = 0;
        while (index < self.memberships.items.len) {
            const link = self.memberships.items[index];
            if (link.isLive()) if (hooks.fontSetOf(link.instance)) |set| {
                if (set.removeCss(self.owner)) continue;
            };
            index += 1;
        }
    }

    /// `was`: the family that it was of, as its descriptor said it, where that may be another one now.
    fn descriptorsChanged(self: *Face, was: ?[]const u8) void {
        for (self.memberships.items) |link| if (link.isLive()) {
            if (hooks.fontSetOf(link.instance)) |set| {
                set.forgetDescribed();
                // Its family may have been another one, whose texts lose it.
                set.othersMayBeNeeded(null);
                set.environmentChanged();
            }
        };
        self.fontsMoved(was);
    }

    /// A face keeps its native status until script asks for the promise
    /// (WebKit FontFace::loadedForBindings/loadForBindings). Creating an
    /// unseen rejected JS promise - during font selection, or for a
    /// constructor's syntax error - would report an unhandled rejection.
    pub fn loadedPromise(self: *Face) !engine.Owned {
        try self.loaded.ensure(self.owner);
        try self.settleLoaded();
        return self.loaded.get(self.owner);
    }

    fn settleLoaded(self: *Face) !void {
        if (!self.loaded.initialized or self.loaded.capability == null) return;
        switch (self.status) {
            .unloaded, .loading => {},
            .loaded => try self.loaded.settle(self.owner, .{ .instance = self.owner }, false),
            .failure => {
                const name = switch (self.failure.?) {
                    .syntax => "SyntaxError",
                    .network => "NetworkError",
                };
                const exception = try engine.createDOMException(self.owner.ctx, name, "The font could not be loaded.");
                defer exception.release();
                try self.loaded.settle(self.owner, exception.borrow(), true);
            },
        }
    }

    pub fn reject(self: *Face, failure: Failure) !void {
        self.status = .failure;
        self.failure = failure;
        // (Behind the sets, which do not choose it from then on.)
        defer self.fontsMoved(null);
        defer self.notifySets();
        try self.settleLoaded();
    }

    /// `font` is the load's.
    fn succeed(self: *Face, font: ?*LoadedFont) !void {
        self.status = .loaded;
        self.font = LoadedFont.share(font);
        defer self.notifySets();
        defer self.fontsMoved(null);
        try self.settleLoaded();
    }

    pub fn setSource(self: *Face, text: []const u8) !bool {
        const realm = self.owner.ctx;
        var context = if (documentOfRealm(realm)) |document|
            try resource_loading.inlineParseContext(document, self.allocator, false, text)
        else if (realm.isWindow())
            return false
        else
            try resource_loading.workerParseContext(self.owner, self.allocator, text);
        defer context.deinit();
        return self.descriptors.setProperty(context.options(), "src", text, "");
    }

    pub fn start(self: *Face) !void {
        if (try self.begin()) |load| load.queue(.next_source);
    }

    /// The load of a face that had none, whose sources are still to be tried; null where there is nothing to start.
    fn begin(self: *Face) !?*FaceLoad {
        // Font Loading 3 §2.2 steps 2–4: a buffer or settled face keeps
        // the same status promise; an unloaded URL face starts once.
        if (self.retired or self.binary or self.status != .unloaded) return null;
        const load = try FaceLoad.create(self, null);
        self.load = load;
        self.status = .loading;
        load.beginLoadEventDelay();
        self.notifySets();
        return load;
    }

    pub fn startBuffer(self: *Face, bytes: []const u8) !void {
        self.binary = true;
        const copy = try self.allocator.dupe(u8, bytes);
        errdefer self.allocator.free(copy);
        const load = try FaceLoad.create(self, copy);
        self.load = load;
        // §2.1 step 3: buffer parsing starts in a task, followed by a
        // separate task for its outcome, just like an asynchronous fetch.
        load.queue(.start_buffer);
    }

    /// The sets have the font, or can have none, or it says something else of itself (`Set.fontsMoved`). `was`: the family that it was of, where that may be another one.
    fn fontsMoved(self: *Face, was: ?[]const u8) void {
        const family = self.getDescriptor("font-family");
        const is_renamed = was != null and !std.mem.eql(u8, was.?, family);
        for (self.memberships.items) |link| if (link.isLive()) {
            const set = hooks.fontSetOf(link.instance) orelse continue;
            set.holdNews();
            defer set.tellNews();
            if (is_renamed) set.fontsMoved(self, was.?, -1);
            set.fontsMoved(self, family, @intFromBool(is_renamed));
        };
    }

    fn notifySets(self: *Face) void {
        for (self.memberships.items) |link| if (link.isLive()) {
            if (hooks.fontSetOf(link.instance)) |set| set.faceStatusChanged(self);
        };
        // (The sets have asked.)
        if (self.status == .loaded or self.status == .failure) self.awaited.clearAndFree(self.allocator);
    }

    /// Whether a text waited for it with a letter that it has not.
    fn lacks(self: *const Face) bool {
        const font = self.font orelse return false;
        for (self.awaited.keys()) |letter| if (!font.has(letter)) return true;
        return false;
    }
};

fn descriptorDefault(comptime name: []const u8) []const u8 {
    return if (std.mem.eql(u8, name, "font-family")) "" else if (std.mem.eql(u8, name, "unicode-range")) "U+0-10FFFF" else if (std.mem.eql(u8, name, "font-display")) "auto" else if (std.mem.eql(u8, name, "size-adjust")) "100%" else "normal";
}

fn documentOfRealm(realm: runtime.Context) ?*runtime.Instance {
    if (!realm.isWindow()) return null;
    const record = realm.getRealm() orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    return interfaces.Window.get_document(global) catch null;
}

/// Fonts4 §4.8.2 processResponse step 2; Loading3 §2.1 step 3 and §2.2
/// steps 4–5: a successful HTTP response alone is not a valid font.
pub const FontValidation = enum { valid, invalid, cannot_validate };
const platform = @import("platform");
// Row131 Q17/D8: Blink DecodeWebFont's input and decompressed-output caps.
const font_limits: platform.FontLimits = .{ .max_bytes = 128 * 1024 * 1024, .max_sfnt_bytes = 128 * 1024 * 1024 };

pub fn validateFontData(allocator: Allocator, bytes: []const u8, fragment: []const u8) Allocator.Error!FontValidation {
    var font: ?*LoadedFont = null;
    defer if (font) |its| its.release();
    return readFontData(allocator, bytes, fragment, &font);
}

/// The same, and a valid font into `font`, OWNED.
fn readFontData(allocator: Allocator, bytes: []const u8, fragment: []const u8, font: *?*LoadedFont) Allocator.Error!FontValidation {
    if (platform.capabilities.font_decoding != .unsupported) {
        if (bytes.len > font_limits.max_bytes) return .invalid;
        var decoded = platform.decodeFont(allocator, .from(bytes), .from(fragment), font_limits) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return .invalid,
        };
        defer decoded.deinit(allocator);
        font.* = try LoadedFont.make(allocator, &decoded, bytes, fragment);
        // Row131 Q21 / protocol.zig decodeFont: a successful face-0
        // fallback validates even when the requested name did not match.
        return .valid;
    } else return .cannot_validate;
}

const resource_loading = @import("resource_loading.zig");
const layout_fonts = @import("layout_fonts.zig");

/// One document-owned transport, shared by equivalent font sources. Design:
/// WebKit CachedFont::beginLoadIfNeeded/didAddClient and CSSFontFaceSource's
/// FontLoadRequest clients. Each client owns its own face's pending activity;
/// this entry owns no platform root and never initiates an unused face.
pub const ResourceEntry = struct {
    allocator: Allocator,
    key: resource_loading.RequestKey,
    status: enum { pending, complete, failed } = .pending,
    validation: ?FontValidation = null,
    /// The font, once it is there.
    font: ?*LoadedFont = null,
    document: ?*runtime.Instance = null,
    document_generation: u64 = 0,
    /// The realm it is fetched for: the document's, or a worker's.
    realm: ?runtime.Context = null,
    /// The load that has this entry to itself, in a worker: nothing there keeps
    /// a cache for its faces.
    sole: ?*FaceLoad = null,
    handle: ?*fetch.algorithms.AsyncFetch = null,
    started: bool = false,
    clients: std.ArrayList(*FaceLoad) = .empty,
    abort_marked: bool = false,

    fn attach(self: *ResourceEntry, client: *FaceLoad) Allocator.Error!void {
        std.debug.assert(client.resource == null);
        if (self.status != .pending) {
            client.takeFont(self.font);
            client.queue(if (self.validation == .valid) .success else .next_source);
            return;
        }
        // Finish the only client-list allocation before taking its ref.
        try self.clients.append(self.allocator, client);
        client.retain();
        client.resource = self;
        if (!self.started) self.start(client) catch self.complete(.invalid);
    }

    /// It is the font that `local(name)` names: read, if this is the first time that a face asks for it.
    fn readLocal(self: *ResourceEntry, name: []const u8) void {
        if (self.started) return;
        self.started = true;
        self.validation = .invalid;
        self.status = .failed;
        const file = (platform.localFontFile(self.allocator, .from(name)) catch null) orelse return;
        defer self.allocator.free(file.slice());
        self.validation = readFontData(self.allocator, file.slice(), "", &self.font) catch .invalid;
        if (self.validation != .valid) return;
        self.status = .complete;
        if (self.font) |font| font.local_name = font.allocator.dupe(u8, name) catch "";
    }

    /// Fetch it for `client`, the first that waits for it.
    fn start(self: *ResourceEntry, client: *const FaceLoad) !void {
        self.started = true;
        self.document = client.document;
        self.document_generation = client.document_generation;
        self.realm = client.realm;
        const global: *runtime.Instance = if (client.document) |document|
            try interfaces.Document.get_defaultView(document) orelse return error.InvalidStateError
        else
            @import("../global_settings.zig").liveGlobalOf(client.realm) orelse return error.InvalidStateError;
        const request = try fetch.internal.InternalRequest.init(self.allocator, self.key.url);
        var request_owned = true;
        defer if (request_owned) request.deinit();
        // CSS Fonts 4 §4.8.2: font requests are CORS, same-origin credentials.
        // The key also preserves the declaration's referrer and policy.
        request.destination = self.key.destination;
        request.mode = self.key.mode;
        request.credentials_mode = self.key.credentials;
        // CSS Values 4 §4.5.4 step 3: use URL credentials for style resources.
        request.use_url_credentials = true;
        request.referrer_policy = self.key.referrer_policy;
        // Step 5: an integrity() modifier's metadata.
        try request.setIntegrityMetadata(self.key.integrity);
        request.initiator_type = if (self.key.origin_clean) .css else null;
        var settings = try @import("../global_settings.zig").requestClient(global);
        defer settings.deinit();
        try fetch.internal.populateRequestFromClient(request, settings.request);
        if (self.key.referrer) |referrer| try request.setReferrerUrl(referrer);
        request_owned = false;
        const handle = try fetch.algorithms.AsyncFetch.start(self.allocator, request, .{}, @import("../agent_fetches.zig").of(client.realm), .{
            .context = self,
            .done = done,
            .alive = alive,
            .gone = gone,
            .finished = finished,
        });
        // (Whoever measures a text has it at once: `Face.neededByText`.)
        if (handle.takeOutcomeAtHand()) |outcome| return done(self, outcome);
        self.handle = handle;
    }

    fn alive(context: *anyopaque) bool {
        const self: *ResourceEntry = @ptrCast(@alignCast(context));
        const document = self.document orelse return self.realm.?.hasEngine();
        return document_activity.activity(document, self.document_generation) != .gone;
    }
    fn gone(context: *anyopaque) void {
        const self: *ResourceEntry = @ptrCast(@alignCast(context));
        // AsyncFetch already terminated; it promises no later callback.
        self.handle = null;
        self.cancel();
    }
    fn finished(context: *anyopaque) void {
        const self: *ResourceEntry = @ptrCast(@alignCast(context));
        self.handle = null;
    }
    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *ResourceEntry = @ptrCast(@alignCast(context));
        var result = outcome catch return self.complete(.invalid);
        defer result.deinit();
        const response = result.response;
        if (response.response_type == .@"error" or !fetch.internal.isOkStatus(response.status)) return self.complete(.invalid);
        const body = response.body orelse return self.complete(.invalid);
        // Fonts4 §4.3.2 / row131 Q21: use the ORIGINAL source's serialized
        // fragment, as WebKit does. No percent decoding or prefetch name
        // rejection: browsers do not perform the draft's preflight skip.
        var source = @import("api_parser").parseURL(self.allocator, self.key.url, null) catch return self.complete(.invalid);
        defer source.deinit();
        self.complete(readFontData(self.allocator, body.getBytes(), source.fragment() orelse "", &self.font) catch .invalid);
    }

    fn complete(self: *ResourceEntry, validation: FontValidation) void {
        const sole = self.keepSole();
        defer if (sole) |load| load.release();
        const hold = engine.holdTeardowns(self.liveRealm());
        defer hold.release();
        self.validation = validation;
        self.status = if (validation == .valid) .complete else .failed;
        while (self.clients.pop()) |client| {
            client.resource = null;
            // Font Loading 3 §2.2: each face gets its own normal outcome
            // task, including a cache hit; no inline promise settlement.
            client.takeFont(self.font);
            client.queue(if (validation == .valid) .success else .next_source);
            client.release();
        }
    }

    fn removeClient(self: *ResourceEntry, client: *FaceLoad) void {
        for (self.clients.items, 0..) |item, index| if (item == client) {
            _ = self.clients.swapRemove(index);
            client.resource = null;
            client.release();
            return;
        };
        unreachable;
    }

    /// The load that has this entry, held: what the entry tells it may be the
    /// last that anybody has of it, and the entry goes with it.
    fn keepSole(self: *ResourceEntry) ?*FaceLoad {
        const load = self.sole orelse return null;
        load.retain();
        return load;
    }

    pub fn cancel(self: *ResourceEntry) void {
        const sole = self.keepSole();
        defer if (sole) |load| load.release();
        const hold = engine.holdTeardowns(self.liveRealm());
        defer hold.release();
        self.abort_marked = false;
        // Terminate first: releasing a client's last pending keep can run
        // native teardown. No callback may retain a freed cache entry.
        if (self.handle) |handle| {
            self.handle = null;
            handle.terminate();
        }
        if (self.status == .pending) {
            self.status = .failed;
            self.validation = .invalid;
        }
        while (self.clients.pop()) |client| {
            client.resource = null;
            // Abandon each resolving capability while its own pending keep
            // still protects the face. Another client's abort may have
            // cleared this client's abort marker before its owner is visited.
            if (client.ownerLive()) if (hooks.fontFaceOf(client.owner)) |face| face.loaded.abandon(client.owner);
            client.cancel();
            client.release();
        }
    }

    fn liveRealm(self: *const ResourceEntry) ?runtime.Context {
        const document = self.document orelse {
            const realm = self.realm orelse return null;
            return if (realm.hasEngine()) realm else null;
        };
        if (runtime.SlabAllocator.generationOf(document) != self.document_generation) return null;
        return document.ctx;
    }

    fn destroy(self: *ResourceEntry) void {
        self.cancel();
        self.clients.deinit(self.allocator);
        self.key.deinit(self.allocator);
        if (self.font) |font| font.release();
        self.allocator.destroy(self);
    }
};

/// Lazy, separate from image completion state. Cache keys own immutable
/// provenance; entries stay address-stable until their document destroys it.
pub const ResourceCache = struct {
    allocator: Allocator,
    entries: std.HashMapUnmanaged(resource_loading.RequestKey, *ResourceEntry, resource_loading.KeyContext, 80) = .empty,

    pub fn init(allocator: Allocator) ResourceCache {
        return .{ .allocator = allocator };
    }
    pub fn deinit(self: *ResourceCache) void {
        var entries = self.entries.valueIterator();
        while (entries.next()) |entry| entry.*.destroy();
        self.entries.deinit(self.allocator);
    }
    pub fn count(self: *const ResourceCache) usize {
        return self.entries.count();
    }
    pub fn getOrPut(self: *ResourceCache, key: resource_loading.RequestKey) Allocator.Error!struct { entry: *ResourceEntry, found_existing: bool } {
        if (self.entries.get(key)) |entry| return .{ .entry = entry, .found_existing = true };
        const entry = try self.allocator.create(ResourceEntry);
        errdefer self.allocator.destroy(entry);
        entry.* = .{ .allocator = self.allocator, .key = try key.clone(self.allocator) };
        errdefer entry.key.deinit(self.allocator);
        try self.entries.putNoClobber(self.allocator, entry.key, entry);
        return .{ .entry = entry, .found_existing = false };
    }
    pub fn markAbort(self: *ResourceCache) bool {
        var marked = false;
        var entries = self.entries.valueIterator();
        while (entries.next()) |entry| {
            entry.*.abort_marked = entry.*.handle != null;
            marked = entry.*.abort_marked or marked;
        }
        return marked;
    }
    pub fn abortMarked(self: *ResourceCache) void {
        var entries = self.entries.valueIterator();
        while (entries.next()) |entry| if (entry.*.abort_marked) entry.*.cancel();
    }
};

/// The periods of a face whose file is not there yet (CSS Fonts 4 3.2): "render with an invisible fallback font face", "render with a fallback font face", and not
/// at all.
pub const FontPeriod = enum { block, swap, failure };

/// How long the texts have waited for a face, by the page's own clock, whose timers a script's stand beside: each moment at which some `font-display` has another
/// period. Nothing here asks whether anybody looks: a page has the same lines for a script as in a picture.
const Waited = enum(u8) {
    /// No text has needed the face.
    never,
    at_first,
    /// "An extremely small block period (100ms or less is recommended in most cases)" is over.
    short,
    /// "A short block period (3s is recommended in most cases)" is.
    long,
    /// The swap period of 3 s that `fallback` has behind the smallest is.
    over,

    fn isUnder(self: Waited, other: Waited) bool {
        return @backingInt(self) < @backingInt(other);
    }

    /// Those that come with time, and how many ms after the first text needed the face.
    const later = [_]struct { Waited, u64 }{ .{ .short, 100 }, .{ .long, 3_000 }, .{ .over, 3_100 } };
};

/// A shared resource and each queued task own this context independently of the face's
/// registry block. WebKit FontFace::fontStateChanged chooses SyntaxError
/// for buffer data and NetworkError for exhausted URL sources; its pending
/// activity keeps an observable loading face through that final outcome.
const FaceLoad = struct {
    allocator: Allocator,
    refs: usize = 1,
    owner: *runtime.Instance,
    owner_generation: u64,
    realm: runtime.Context,
    document: ?*runtime.Instance,
    document_generation: u64,
    sources: ?Sources,
    next_source: usize = 0,
    bytes: ?[]u8,
    /// The font, once it is there.
    font: ?*LoadedFont = null,
    resource: ?*ResourceEntry = null,
    /// The fetch of the source under way, in a worker (`ResourceEntry.sole`).
    own: ?*ResourceEntry = null,
    attached: bool = true,
    canceled: bool = false,
    kept: bool = false,
    queued: bool = false,
    action: Action = .next_source,
    /// While `tryAtOnce` runs: the source that was tried is none, and the next one is to be.
    at_once: ?enum { waits, next } = null,
    abort_marked: bool = false,
    /// The font download timer of CSS Fonts 4 3.2: how far it is, and what still comes of it, whose timers hold this load (window_documents.startTimeoutSteps). Each has its own, all from the same
    /// moment: a page that is busy for four seconds has waited as long as one that is not.
    waited: Waited = .never,
    timers: [Waited.later.len]?usize = @splat(null),
    /// Whether this load delays its document's load event (start to
    /// finishPending: beginLoadEventDelay, endLoadEventDelay).
    delaying_load_event: bool = false,

    const Action = enum { start_buffer, next_source, success, failure };

    fn create(face: *Face, bytes: ?[]u8) !*FaceLoad {
        const allocator = face.allocator;
        const self = try allocator.create(FaceLoad);
        errdefer allocator.destroy(self);
        const document = documentOfRealm(face.owner.ctx);
        self.* = .{
            .allocator = allocator,
            .owner = face.owner,
            .owner_generation = face.generation,
            .realm = face.owner.ctx,
            .document = document,
            .document_generation = if (document) |doc| runtime.SlabAllocator.generationOf(doc) else 0,
            .sources = if (face.descriptors.sources) |*sources| try cloneSources(allocator, sources) else null,
            .bytes = bytes,
        };
        // A keep the engine could not record is not taken (lane traceerr1):
        // the load reads its face through owner_generation.
        self.kept = if (engine.keepPlatformObjectAliveChecked(self.owner)) |_| true else |_| false;
        return self;
    }

    fn retain(self: *FaceLoad) void {
        self.refs += 1;
    }

    fn takeFont(self: *FaceLoad, font: ?*LoadedFont) void {
        if (self.font) |old| old.release();
        self.font = LoadedFont.share(font);
    }
    fn release(self: *FaceLoad) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        std.debug.assert(self.resource == null and !self.kept);
        self.dropOwn();
        if (self.sources) |*sources| sources.deinit();
        if (self.bytes) |bytes| self.allocator.free(bytes);
        if (self.font) |font| font.release();
        self.allocator.destroy(self);
    }
    fn dropOwn(self: *FaceLoad) void {
        const entry = self.own orelse return;
        self.own = null;
        entry.sole = null;
        entry.destroy();
    }
    fn ownerLive(self: *const FaceLoad) bool {
        return self.attached and self.realm.hasEngine() and runtime.SlabAllocator.generationOf(self.owner) == self.owner_generation;
    }
    fn current(self: *const FaceLoad) bool {
        return !self.canceled and self.ownerLive();
    }
    fn finishPending(self: *FaceLoad) void {
        self.endLoadEventDelay();
        self.endPeriods();
        if (self.kept) {
            self.kept = false;
            if (self.ownerLive()) engine.releasePlatformObject(self.owner);
        }
    }
    fn cancel(self: *FaceLoad) void {
        self.canceled = true;
        self.abort_marked = false;
        if (self.resource) |resource| resource.removeClient(self);
        self.finishPending();
    }
    /// CSS Fonts 4 3.2: "the font face's font download timer is started". (A worker has no lines that could move: nobody waits there, and its canvases have the font from when it comes.)
    fn beginPeriods(self: *FaceLoad) void {
        self.waited = .at_first;
        inline for (Waited.later, 0..) |step, i| switch (window_documents.startTimeoutSteps(self.realm, step[1], &Timed(i).steps, self)) {
            .started => |key| {
                self.timers[i] = key;
                self.retain();
            },
            .never, .elsewhere => {},
        };
    }
    fn endPeriods(self: *FaceLoad) void {
        for (&self.timers) |*timer| if (timer.*) |key| {
            timer.* = null;
            // (Where it cannot be taken back, `Timed.dropped` has let go.)
            if (window_documents.cancelTimeoutSteps(key)) self.release();
        };
    }
    /// The timer of `Waited.later[i]`.
    fn Timed(comptime i: usize) type {
        return struct {
            const steps: window_documents.TimeoutSteps = .{ .completed = completed, .cleared = dropped, .dropped = dropped };
            fn completed(data: *anyopaque) void {
                const self: *FaceLoad = @ptrCast(@alignCast(data));
                defer self.release();
                self.timers[i] = null;
                self.haveWaited(Waited.later[i][0]);
            }
            fn dropped(data: *anyopaque) void {
                const self: *FaceLoad = @ptrCast(@alignCast(data));
                self.timers[i] = null;
                self.release();
            }
        };
    }
    fn haveWaited(self: *FaceLoad, waited: Waited) void {
        if (!self.current()) return;
        const face = hooks.fontFaceOf(self.owner) orelse return;
        // A file that is there by now is in time, though its task is still to run.
        if (face.status != .loading or self.font != null) return;
        const was = face.period();
        self.waited = waited;
        const is = face.period();
        if (is == was) return;
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        for (face.memberships.items) |link| if (link.isLive()) if (hooks.fontSetOf(link.instance)) |set| set.periodBegins(face, is);
        if (is == .failure) face.fontsMoved(null);
    }
    fn destroy(self: *FaceLoad) void {
        self.cancel();
        self.attached = false;
        self.release();
    }
    fn queue(self: *FaceLoad, action: Action) void {
        if (!self.current()) return;
        // CSS Font Loading 2.2 load() step 5 "queue a task" - a global task
        // given the font face's relevant global (lane queuetask1): a Window's
        // names the Window, a worker's none.
        if (self.realm.getOptionalEventLoop() == null) {
            self.cancel();
            return;
        }
        if (self.at_once != null and action == .next_source) {
            self.at_once = .next;
            return;
        }
        std.debug.assert(!self.queued);
        self.action = action;
        self.queued = true;
        self.retain();
        // Font Loading's font-loading task source uses the live FIFO queue
        // until the separately recorded source-aware scheduler lands (Q15).
        runtime.global_tasks.queueRealmGlobalTask(self.realm, .font_loading, run, self, drop) catch drop(self);
    }
    fn run(context: ?*anyopaque) void {
        const self: *FaceLoad = @ptrCast(@alignCast(context orelse return));
        defer self.release();
        self.queued = false;
        if (!self.current()) return;
        engine.runTaskInRealm(self.realm, steps, self) catch {};
    }
    fn drop(context: ?*anyopaque) void {
        const self: *FaceLoad = @ptrCast(@alignCast(context orelse return));
        self.queued = false;
        self.cancel();
        self.release();
    }
    fn steps(context: ?*anyopaque) void {
        const self: *FaceLoad = @ptrCast(@alignCast(context orelse return));
        if (!self.current()) return;
        const face = hooks.fontFaceOf(self.owner) orelse return;
        switch (self.action) {
            .start_buffer => {
                face.status = .loading;
                face.notifySets();
                // Loading3 §2.1 step 3: buffer fonts have no URL fragment;
                // outcome tasks and their existing error names are unchanged.
                const validation = readFontData(self.allocator, self.bytes orelse &.{}, "", &self.font) catch .invalid;
                self.queue(if (validation == .valid) .success else .failure);
            },
            .next_source => self.tryNext(),
            .success, .failure => {
                defer self.finishPending();
                // The texts have it since they needed it (`Face.neededByText`).
                if (face.status == .loaded) {
                    face.settleLoaded() catch {};
                    return;
                }
                // It has come, and no text is to have it any more.
                const is_out = face.isOut();
                if (is_out) self.takeFont(null);
                if (self.action == .failure or is_out) face.reject(if (face.binary) .syntax else .network) catch {} else face.succeed(self.font) catch {};
            },
        }
    }
    fn tryNext(self: *FaceLoad) void {
        const sources = self.sources orelse {
            self.queue(.failure);
            return;
        };
        while (self.next_source < sources.items.len) {
            const source = sources.items[self.next_source];
            self.next_source += 1;
            if (source.kind == .local) {
                self.startLocal(source.value) catch continue;
                return;
            }
            const resource = source.resource orelse continue;
            if (!resource.valid) continue;
            self.startFetch(resource) catch continue;
            return;
        }
        self.queue(.failure);
    }
    /// The sources one behind the other for as long as each is known at once to be none, as `local()` is: a text needs the font.
    fn tryAtOnce(self: *FaceLoad) void {
        defer self.at_once = null;
        while (true) {
            self.at_once = .waits;
            self.tryNext();
            if (self.at_once.? == .waits) return;
        }
    }
    /// The document's fonts; null in a worker, which keeps none.
    fn cacheOf(self: *const FaceLoad) !?*ResourceCache {
        const document = self.document orelse return if (self.realm.isWindow()) error.InvalidStateError else null;
        if (document_activity.activity(document, self.document_generation) == .gone) return error.InvalidStateError;
        const style = hooks.engineOf(document) orelse return error.InvalidStateError;
        return try (try style.ensureResourceState(document)).ensureFontCache();
    }

    /// CSS Fonts 4 4.3.3.1: the font that is called `name`, which is there at once or not at all. Without a layout nobody measures a text in it, and there is none.
    fn startLocal(self: *FaceLoad, name: []const u8) !void {
        if (platform.capabilities.font_decoding == .unsupported or platform.capabilities.layout == .unsupported) return error.NotSupported;
        const url = try std.fmt.allocPrint(self.allocator, "local:{s}", .{name});
        defer self.allocator.free(url);
        // (No URL that is fetched begins so.)
        const key: resource_loading.RequestKey = .{ .url = url, .destination = .font, .mode = .cors, .credentials = .same_origin };
        const entry = if (try self.cacheOf()) |kept| (try kept.getOrPut(key)).entry else try self.makeOwn(key);
        entry.readLocal(name);
        try entry.attach(self);
    }

    fn startFetch(self: *FaceLoad, resource: values.ResourceUrl) !void {
        const cache = try self.cacheOf();
        var key: resource_loading.RequestKey = .{ .url = resource.url, .destination = .font, .mode = .cors, .credentials = .same_origin };
        if (resource.source) |source| {
            key.referrer = source.referrer;
            key.referrer_policy = fetch.internal.policy_container.parseReferrerPolicyHeader(source.referrer_policy);
            key.origin_clean = source.origin_clean;
        }
        // A file has no headers that could let its page have it, and a page that is a file has an origin that no other is the same as: by the letter none could
        // show the fonts that lie beside it. Chrome 160, Firefox 162 and Safari 27.3 all do. Which page may read a file at all is fetch's to say.
        if (std.ascii.startsWithIgnoreCase(resource.url, "file:")) key.mode = .no_cors;
        // CSS Values 4 §4.5.4 step 5: the url()'s request modifier steps.
        resource_loading.applyModifiers(&key, resource.modifiers);
        const entry = if (cache) |kept| (try kept.getOrPut(key)).entry else try self.makeOwn(key);
        try entry.attach(self);
    }

    /// The entry of a worker's face for its next source: this load's own.
    fn makeOwn(self: *FaceLoad, key: resource_loading.RequestKey) !*ResourceEntry {
        self.dropOwn();
        const entry = try self.allocator.create(ResourceEntry);
        errdefer self.allocator.destroy(entry);
        entry.* = .{ .allocator = self.allocator, .key = try key.clone(self.allocator), .sole = self };
        self.own = entry;
        return entry;
    }

    /// A URL face's load delays its document's load event from the moment
    /// it starts (Face.start: the FontFace load() steps, synchronously -
    /// its fetch begins in a later task, after which the load event may
    /// already have been queued) until the face has loaded or failed, as the
    /// browsers' do - Gecko's FontFaceSet blocks onload while it is loading
    /// (FontFaceSetDocumentImpl BlockOnload), Blink's font fetch is a
    /// load-blocking request of the document's ResourceFetcher. No spec says
    /// so; so a test that registers its subtests when document.fonts.load()
    /// settles still runs them before load
    /// (css/css-text-decor/parsing/text-decoration-inset-computed.html ran
    /// its first subtest only: Chrome 157 16/16, Firefox 160 10/16 - the 6
    /// it fails are percentages it does not support).
    fn beginLoadEventDelay(self: *FaceLoad) void {
        if (self.delaying_load_event) return;
        const document = self.document orelse return;
        if (document_activity.activity(document, self.document_generation) == .gone) return;
        @import("../document_lifecycle.zig").delayLoadEvent(document);
        self.delaying_load_event = true;
    }

    /// The end of startFetch's load-event delay, on every path a load ends
    /// by (success, failure, cancel): a document that is gone is skipped.
    fn endLoadEventDelay(self: *FaceLoad) void {
        if (!self.delaying_load_event) return;
        self.delaying_load_event = false;
        const document = self.document orelse return;
        if (document_activity.activity(document, self.document_generation) == .gone) return;
        @import("../document_lifecycle.zig").undelayLoadEvent(document);
    }
};

fn cloneSources(allocator: Allocator, original: *const Sources) Allocator.Error!Sources {
    var sources = (try parseSources(allocator, original.serialized)) orelse unreachable;
    errdefer sources.deinit();
    std.debug.assert(sources.items.len == original.items.len);
    for (sources.items, original.items) |*copy, source| {
        if (source.resource) |resource| copy.resource = try resource.clone(allocator, 0);
    }
    return sources;
}

pub const Descriptor = enum {
    family,
    style,
    weight,
    stretch,
    unicode_range,
    feature_settings,
    variation_settings,
    display,
    ascent_override,
    descent_override,
    line_gap_override,
    size,
    size_adjust,
    named_instance,
    language_override,
    superscript_position_override,
    subscript_position_override,
    superscript_size_override,
    subscript_size_override,
};

pub const UnicodeRange = struct {
    first: u21,
    last: u21,

    pub fn contains(self: UnicodeRange, codepoint: u21) bool {
        return codepoint >= self.first and codepoint <= self.last;
    }
};

/// CSS Fonts 4 §4.2: one <font-family-name>, unlike the font-family
/// property's list. Reuse that property's parser and CSS string serializer;
/// validate the descriptor's narrower grammar before calling it.
fn familyDescriptor(allocator: Allocator, text: []const u8) Allocator.Error!?[]u8 {
    var check = Stream.init(text);
    const first = check.next();
    if (first.token_type == .string) {
        if (!check.atEnd()) return null;
    } else if (first.token_type == .ident) {
        var words: usize = 1;
        while (!check.atEnd()) : (words += 1) {
            if (check.next().token_type != .ident) return null;
        }
        if (words == 1) {
            const name = try css.tokenizer.decode(allocator, first.value);
            defer allocator.free(name);
            if (css.properties.isGenericFamily(name) or values.CssWide.parse(name) != null or
                std.ascii.eqlIgnoreCase(name, "default")) return null;
        }
    } else return null;
    var stream = Stream.init(text);
    const value = (try css.properties.parseLonghand(.{ .allocator = allocator }, .font_family, &stream)) orelse return null;
    defer value.release();
    return try allocator.dupe(u8, value.font_family.text);
}

/// CSSWG #6236 (2026-03-11): the FontFace API accepts a family name as
/// text, including names that CSS requires quoting. Chrome/Safari preserve
/// whitespace too (fontface-invalid-family.tentative.html). A stylesheet
/// descriptor still uses familyDescriptor's CSS grammar.
pub fn apiFamily(allocator: Allocator, name: []const u8) Allocator.Error![]u8 {
    if (try familyDescriptor(allocator, name)) |parsed| {
        if (std.mem.eql(u8, parsed, name) and (name.len == 0 or (name[0] != '"' and name[0] != '\''))) return parsed;
        allocator.free(parsed);
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try values.appendString(name, &out, allocator);
    return try out.toOwnedSlice(allocator);
}

fn ident(token: css.Token, name: []const u8) bool {
    return token.token_type == .ident and css.tokenizer.nameEql(token.value, name);
}

fn oneKeyword(allocator: Allocator, stream: *Stream, allowed: []const []const u8) Allocator.Error!?[]u8 {
    const token = stream.next();
    if (!stream.atEnd()) return null;
    for (allowed) |name| if (ident(token, name)) return try allocator.dupe(u8, name);
    return null;
}

const Numeric = struct {
    value: f64,
    keyword: ?[]const u8 = null,
    suffix: []const u8 = "",

    fn append(self: Numeric, allocator: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
        if (self.keyword) |name| {
            try out.appendSlice(allocator, name);
        } else {
            try values.appendNumber(self.value, out, allocator);
            try out.appendSlice(allocator, self.suffix);
        }
    }
};

fn numeric(token: css.Token, kind: Descriptor) ?Numeric {
    const n = token.numeric_value;
    switch (kind) {
        .weight => {
            if (ident(token, "normal")) return .{ .value = 400, .keyword = "normal" };
            if (ident(token, "bold")) return .{ .value = 700, .keyword = "bold" };
            if (token.token_type != .number or n == null or n.? < 1 or n.? > 1000) return null;
        },
        .stretch => {
            const widths = .{
                .{ "ultra-condensed", 50.0 }, .{ "extra-condensed", 62.5 },
                .{ "condensed", 75.0 },       .{ "semi-condensed", 87.5 },
                .{ "normal", 100.0 },         .{ "semi-expanded", 112.5 },
                .{ "expanded", 125.0 },       .{ "extra-expanded", 150.0 },
                .{ "ultra-expanded", 200.0 },
            };
            inline for (widths) |width| if (ident(token, width[0])) return .{ .value = width[1], .keyword = width[0] };
            if (token.token_type != .percentage or n == null or !std.math.isFinite(n.?) or n.? < 0) return null;
            return .{ .value = n.?, .suffix = "%" };
        },
        .style => {
            if (token.token_type != .dimension or n == null) return null;
            const unit = token.unit orelse return null;
            const degrees = if (css.tokenizer.nameEql(unit, "deg")) n.? else if (css.tokenizer.nameEql(unit, "grad")) n.? * 0.9 else if (css.tokenizer.nameEql(unit, "turn")) n.? * 360 else if (css.tokenizer.nameEql(unit, "rad")) n.? * 180 / std.math.pi else return null;
            if (!std.math.isFinite(degrees) or degrees < -90 or degrees > 90) return null;
            return .{ .value = degrees, .suffix = "deg" };
        },
        .ascent_override, .descent_override, .line_gap_override => {
            if (token.token_type != .percentage or n == null or !std.math.isFinite(n.?) or n.? < 0) return null;
            return .{ .value = n.?, .suffix = "%" };
        },
        else => unreachable,
    }
    if (!std.math.isFinite(n.?)) return null;
    return .{ .value = n.? };
}

const StretchEndpoint = union(enum) {
    literal: Numeric,
    calculation: values.Value,

    fn consume(allocator: Allocator, stream: *Stream) Allocator.Error!?StretchEndpoint {
        if (css.math_values.isFunction(stream.peek())) {
            const value = try css.properties.mathValue(.{ .allocator = allocator }, stream, .{ .kind = .percentage, .minimum = 0 }) orelse return null;
            return .{ .calculation = value };
        }
        return .{ .literal = numeric(stream.next(), .stretch) orelse return null };
    }

    fn release(self: StretchEndpoint) void {
        if (self == .calculation) self.calculation.release();
    }

    fn append(self: StretchEndpoint, allocator: Allocator, out: *std.ArrayList(u8)) Allocator.Error!void {
        switch (self) {
            .literal => |value| try value.append(allocator, out),
            .calculation => |value| try css.properties.serializeValue(.font_width, value, out, allocator),
        }
    }

    fn eql(a: StretchEndpoint, b: StretchEndpoint) bool {
        return switch (a) {
            .literal => |value| b == .literal and value.value == b.literal.value,
            .calculation => |value| b == .calculation and value.eql(b.calculation),
        };
    }
};

fn stretchDescriptor(allocator: Allocator, stream: *Stream) Allocator.Error!?[]u8 {
    // Fonts 4 §4.4 / Values 4 §10.12: literal bounds are checked by numeric,
    // while math records the nonnegative range for use, without clamping here.
    // Q62 follows Gecko font_face.rs impl_range!/FontWidthRange and specified
    // Percentage's NumericUnion PartialEq: compare simplified specified arms,
    // never a calculation's numeric result with a literal; sort only at compute.
    const first = try StretchEndpoint.consume(allocator, stream) orelse return null;
    defer first.release();
    var second: ?StretchEndpoint = null;
    defer if (second) |value| value.release();
    if (!stream.atEnd()) {
        second = try StretchEndpoint.consume(allocator, stream) orelse return null;
        if (!stream.atEnd()) return null;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try first.append(allocator, &out);
    if (second) |value| if (!first.eql(value)) {
        try out.append(allocator, ' ');
        try value.append(allocator, &out);
    };
    return try out.toOwnedSlice(allocator);
}

/// CSS Fonts 4 §4.4 and §13.2: specified endpoints keep their order;
/// matching sorts them. Equal specified endpoints serialize as one value.
fn numericDescriptor(allocator: Allocator, kind: Descriptor, stream: *Stream) Allocator.Error!?[]u8 {
    const token = stream.peek();
    // All three browsers reject left/right (integrator fontstyle probe,
    // 2026-10-22). CSSWG #9392 remains an explicit follow-up.
    if (kind == .style and !ident(token, "oblique")) return oneKeyword(allocator, stream, &.{ "auto", "normal", "italic" });
    if ((kind == .weight or kind == .stretch) and ident(token, "auto")) return oneKeyword(allocator, stream, &.{"auto"});
    if (kind == .stretch) return stretchDescriptor(allocator, stream);
    const metric = kind == .ascent_override or kind == .descent_override or kind == .line_gap_override;
    if (metric and ident(token, "normal")) return oneKeyword(allocator, stream, &.{"normal"});
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    if (kind == .style) {
        _ = stream.next();
        try out.appendSlice(allocator, "oblique");
        if (stream.atEnd()) return try out.toOwnedSlice(allocator);
        try out.append(allocator, ' ');
    }
    const first = numeric(stream.next(), kind) orelse return null;
    try first.append(allocator, &out);
    if (!stream.atEnd()) {
        if (metric) return null;
        const second = numeric(stream.next(), kind) orelse return null;
        if (!stream.atEnd()) return null;
        if (second.value != first.value) {
            try out.append(allocator, ' ');
            try second.append(allocator, &out);
        }
    }
    return try out.toOwnedSlice(allocator);
}

/// CSS Fonts 4 §4.6 / §6.13 / §8.2: four printable ASCII tag bytes,
/// followed by a non-negative integer feature index or a variation number.
fn tagDescriptor(allocator: Allocator, kind: Descriptor, stream: *Stream) Allocator.Error!?[]u8 {
    if (ident(stream.peek(), "normal")) return oneKeyword(allocator, stream, &.{"normal"});
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    while (true) {
        const tag_token = stream.next();
        if (tag_token.token_type != .string) return null;
        const tag = try css.tokenizer.decode(allocator, tag_token.stringContents());
        defer allocator.free(tag);
        if (tag.len != 4) return null;
        for (tag) |byte| if (byte < 0x20 or byte > 0x7e) return null;
        try values.appendString(tag, &out, allocator);
        const token = stream.peek();
        var value: f64 = 1;
        if (kind == .variation_settings) {
            if (token.token_type != .number or token.numeric_value == null) return null;
            value = token.numeric_value.?;
            _ = stream.next();
        } else if (token.token_type == .number) {
            if (!token.is_integer or token.numeric_value == null or token.numeric_value.? < 0) return null;
            value = token.numeric_value.?;
            _ = stream.next();
        } else if (ident(token, "on") or ident(token, "off")) {
            value = if (ident(token, "on")) 1 else 0;
            _ = stream.next();
        }
        if (!std.math.isFinite(value)) return null;
        if (kind == .variation_settings or value != 1) {
            try out.append(allocator, ' ');
            try values.appendNumber(value, &out, allocator);
        }
        if (stream.atEnd()) break;
        if (stream.next().token_type != .comma) return null;
        try out.appendSlice(allocator, ", ");
    }
    return try out.toOwnedSlice(allocator);
}

pub fn parseDescriptor(allocator: Allocator, kind: Descriptor, text: []const u8) Allocator.Error!?[]u8 {
    if (@backingInt(kind) >= @backingInt(Descriptor.ascent_override)) return extendedDescriptor(allocator, kind, text);
    if (kind == .family) return familyDescriptor(allocator, text);
    if (kind == .unicode_range) {
        const ranges = (try parseUnicodeRanges(allocator, text)) orelse return null;
        defer allocator.free(ranges);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        for (ranges, 0..) |range, index| {
            if (index != 0) try out.appendSlice(allocator, ", ");
            var buffer: [32]u8 = undefined;
            const serialized = if (range.first == range.last)
                std.fmt.bufPrint(&buffer, "U+{X}", .{range.first}) catch unreachable
            else
                std.fmt.bufPrint(&buffer, "U+{X}-{X}", .{ range.first, range.last }) catch unreachable;
            try out.appendSlice(allocator, serialized);
        }
        return try out.toOwnedSlice(allocator);
    }
    var stream = Stream.init(text);
    return switch (kind) {
        .style, .weight, .stretch, .ascent_override, .descent_override, .line_gap_override => numericDescriptor(allocator, kind, &stream),
        .display => oneKeyword(allocator, &stream, &.{ "auto", "block", "swap", "fallback", "optional" }),
        .feature_settings, .variation_settings => tagDescriptor(allocator, kind, &stream),
        else => unreachable,
    };
}

fn nextNonWhitespace(tokenizer: *css.Tokenizer) css.Token {
    while (true) {
        const token = tokenizer.next();
        if (token.token_type != .whitespace) return token;
    }
}

/// CSS Syntax 3 §4.3.14 is a descriptor-only tokenization mode. The
/// common tokenizer handles comments/whitespace; only its U+ range token
/// (not produced in normal CSS tokenization) is consumed here. CSS Fonts 4
/// §4.5 then rejects reversed/out-of-Unicode ranges, including six '?'.
pub fn parseUnicodeRanges(allocator: Allocator, text: []const u8) Allocator.Error!?[]UnicodeRange {
    var ranges: std.ArrayList(UnicodeRange) = .empty;
    defer ranges.deinit(allocator);
    var tokenizer = css.Tokenizer.init(text);
    while (true) {
        const token = nextNonWhitespace(&tokenizer);
        if (token.token_type != .ident or token.value.len != 1 or std.ascii.toLower(token.value[0]) != 'u') return null;
        var position = tokenizer.pos;
        if (position >= text.len or text[position] != '+') return null;
        position += 1;
        var first: u32 = 0;
        var digits: usize = 0;
        while (position < text.len and digits < 6 and std.ascii.isHex(text[position])) : (digits += 1) {
            first = first * 16 + (std.fmt.charToDigit(text[position], 16) catch unreachable);
            position += 1;
        }
        var questions: usize = 0;
        while (position < text.len and digits + questions < 6 and text[position] == '?') : (questions += 1) position += 1;
        if (digits + questions == 0) return null;
        var last = first;
        if (questions != 0) {
            for (0..questions) |_| {
                first *= 16;
                last = last * 16 + 15;
            }
        } else if (position + 1 < text.len and text[position] == '-' and std.ascii.isHex(text[position + 1])) {
            position += 1;
            digits = 0;
            last = 0;
            while (position < text.len and digits < 6 and std.ascii.isHex(text[position])) : (digits += 1) {
                last = last * 16 + (std.fmt.charToDigit(text[position], 16) catch unreachable);
                position += 1;
            }
        }
        if (last > 0x10ffff or first > last) return null;
        try ranges.append(allocator, .{ .first = @intCast(first), .last = @intCast(last) });
        tokenizer.pos = position;
        const after = nextNonWhitespace(&tokenizer);
        if (after.token_type == .eof) break;
        if (after.token_type != .comma) return null;
    }
    return try ranges.toOwnedSlice(allocator);
}

/// CSS Fonts 4 §4.5: do not download a face for text outside its range.
pub fn textIntersects(ranges: []const UnicodeRange, text: []const u8) bool {
    // FontFaceSet's sample text is CSSOMString (DOMString), represented
    // by WTF-8. An unpaired surrogate must not discard adjacent characters.
    var points = @import("infra").wtf8.codePoints(text);
    while (points.next()) |codepoint| {
        for (ranges) |range| if (range.contains(codepoint)) return true;
    }
    return false;
}

pub const Source = struct {
    pub const Kind = enum { local, url };
    kind: Kind,
    /// Decoded family name or URL, before resolution against its source.
    value: []u8,
    serialized: []u8,
    /// End of the URL component, before format()/tech() hints.
    url_end: usize,
    /// Captured only when this source is installed in an owning rule/face.
    resource: ?values.ResourceUrl = null,
    /// CSS Values 5 §4.1.1: the url()'s request modifiers, owned (the
    /// captured resource carries its own copy).
    modifiers: values.RequestModifiers = .{},

    fn deinit(self: Source, allocator: Allocator) void {
        if (self.resource) |resource| resource.deinit(allocator);
        var modifiers = self.modifiers;
        modifiers.deinitOwned(allocator);
        allocator.free(self.value);
        allocator.free(self.serialized);
    }
};

pub const Sources = struct {
    allocator: Allocator,
    items: []Source,
    serialized: []u8,

    pub fn deinit(self: *Sources) void {
        for (self.items) |source| source.deinit(self.allocator);
        self.allocator.free(self.items);
        self.allocator.free(self.serialized);
    }
};

/// Provisional platform support, separate from syntax and font-data
/// validation (liaison Q8). color-svg follows Firefox 158/Safari 27 over
/// Chrome 151 (2026-10-22 integrator cv-{chrome,firefox,safari}.json probes).
/// collection remains valid src syntax even though supports() is false.
/// Reconcile with the platform font capability;
/// recognizing a hint NEVER makes downloaded bytes a valid font.
pub fn provisionallySupportsFontHint(kind: enum { format, tech }, name: []const u8) bool {
    const supported: []const []const u8 = switch (kind) {
        .format => &.{ "collection", "opentype", "truetype", "woff", "woff2", "opentype-variations", "truetype-variations", "woff-variations", "woff2-variations" },
        .tech => &.{ "features-opentype", "features-aat", "color-colrv0", "color-colrv1", "color-sbix", "color-cbdt", "color-svg", "variations", "palettes" },
    };
    for (supported) |entry| if (std.ascii.eqlIgnoreCase(entry, name)) return true;
    return false;
}

fn function(token: css.Token, name: []const u8) bool {
    return token.token_type == .function and css.tokenizer.nameEql(token.value, name);
}

/// CSS Fonts 4 §4.3.1: parse each top-level comma component independently.
/// The common tokenizer protects strings, escaped commas and bad URLs;
/// balanced functions protect the commas inside tech().
pub fn parseSources(allocator: Allocator, text: []const u8) Allocator.Error!?Sources {
    var entries: std.ArrayList(Source) = .empty;
    defer entries.deinit(allocator);
    errdefer for (entries.items) |source| source.deinit(allocator);
    var serialized: std.ArrayList(u8) = .empty;
    defer serialized.deinit(allocator);
    var tokenizer = css.Tokenizer.init(text);
    var depth: usize = 0;
    var begin: usize = 0;
    while (true) {
        const token = tokenizer.next();
        switch (token.token_type) {
            .left_paren, .left_bracket, .left_brace => depth += 1,
            .right_paren, .right_bracket, .right_brace => depth -|= 1,
            else => {},
        }
        if (token.token_type == .eof or (token.token_type == .comma and depth == 0)) {
            const end = if (token.token_type == .eof) text.len else @intFromPtr(token.value.ptr) - @intFromPtr(text.ptr);
            if (try parseSource(allocator, text[begin..end])) |source| {
                var owned = source;
                errdefer owned.deinit(allocator);
                if (entries.items.len != 0) try serialized.appendSlice(allocator, ", ");
                try serialized.appendSlice(allocator, source.serialized);
                try entries.append(allocator, source);
            }
            begin = tokenizer.pos;
            if (token.token_type == .eof) break;
        }
    }
    if (entries.items.len == 0) return null;
    const output = try serialized.toOwnedSlice(allocator);
    errdefer allocator.free(output);
    return .{ .allocator = allocator, .items = try entries.toOwnedSlice(allocator), .serialized = output };
}

fn parseSource(allocator: Allocator, text: []const u8) Allocator.Error!?Source {
    var stream = Stream.init(text);
    const first = stream.next();
    var kind: Source.Kind = .url;
    var value: []u8 = undefined;
    var modifiers: values.RequestModifiers = .{};
    if (function(first, "local")) {
        kind = .local;
        if (stream.next().token_type != .left_paren) return null;
        const begin = stream.tok.pos;
        var end = begin;
        while (true) {
            const token = stream.next();
            if (token.token_type == .eof) return null;
            if (token.token_type == .right_paren) {
                end = @intFromPtr(token.value.ptr) - @intFromPtr(text.ptr);
                break;
            }
            if (token.token_type != .ident and token.token_type != .string) return null;
        }
        if (!stream.atEnd()) return null;
        const canonical = (try familyDescriptor(allocator, text[begin..end])) orelse return null;
        defer allocator.free(canonical);
        var family = Stream.init(canonical);
        const token = family.next();
        value = if (token.token_type == .string)
            try css.tokenizer.decode(allocator, token.stringContents())
        else
            try allocator.dupe(u8, canonical);
    } else if (first.token_type == .url) {
        value = try css.tokenizer.decode(allocator, first.value);
    } else if (function(first, "url") or function(first, "src")) {
        if (stream.next().token_type != .left_paren) return null;
        const token = stream.next();
        if (token.token_type != .string) return null;
        // Values 5 §4.1.1: request modifiers after the string, through the
        // url()'s ")" (Chrome, css/css-values/urls/url-request-modifiers-
        // font-face-parsing.html).
        modifiers = (try values.RequestModifiers.consume(allocator, &stream)) orelse return null;
        value = css.tokenizer.decode(allocator, token.stringContents()) catch |err| {
            modifiers.deinitOwned(allocator);
            return err;
        };
    } else return null;
    var keep_value = false;
    defer if (!keep_value) {
        allocator.free(value);
        modifiers.deinitOwned(allocator);
    };
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    try out.appendSlice(allocator, if (kind == .local) "local(" else "url(");
    try values.appendString(value, &out, allocator);
    try modifiers.serialize(&out, allocator);
    try out.append(allocator, ')');
    const url_end = out.items.len;
    if (kind == .url and function(stream.peek(), "format")) {
        _ = stream.next();
        if (stream.next().token_type != .left_paren) return null;
        const token = stream.next();
        if ((token.token_type != .string and token.token_type != .ident) or stream.next().token_type != .right_paren) return null;
        const decoded = try css.tokenizer.decode(allocator, if (token.token_type == .string) token.stringContents() else token.value);
        defer allocator.free(decoded);
        _ = std.ascii.lowerString(decoded, decoded);
        // Legacy -variations names are strings only, not format keywords.
        if (token.token_type == .ident and std.mem.endsWith(u8, decoded, "-variations")) return null;
        if (!provisionallySupportsFontHint(.format, decoded)) return null;
        try out.appendSlice(allocator, " format(");
        if (token.token_type == .string) try values.appendString(decoded, &out, allocator) else try out.appendSlice(allocator, decoded);
        try out.append(allocator, ')');
    }
    if (kind == .url and function(stream.peek(), "tech")) {
        _ = stream.next();
        if (stream.next().token_type != .left_paren) return null;
        try out.appendSlice(allocator, " tech(");
        while (true) {
            const token = stream.next();
            if (token.token_type != .ident) return null;
            const decoded = try css.tokenizer.decode(allocator, token.value);
            defer allocator.free(decoded);
            _ = std.ascii.lowerString(decoded, decoded);
            if (!provisionallySupportsFontHint(.tech, decoded)) return null;
            try out.appendSlice(allocator, decoded);
            const separator = stream.next();
            if (separator.token_type == .right_paren) break;
            if (separator.token_type != .comma) return null;
            try out.appendSlice(allocator, ", ");
        }
        try out.append(allocator, ')');
    }
    if (!stream.atEnd()) return null;
    const serialized = try out.toOwnedSlice(allocator);
    keep_value = true;
    return .{ .kind = kind, .value = value, .serialized = serialized, .url_end = url_end, .modifiers = modifiers };
}

/// CSS Fonts 4 §§4.7/4.10 and Fonts 5 §§4.3–4.6. Two-axis metric
/// values differ from a variable-font range: omitted line metrics default
/// to normal, whereas omitted superscript/subscript metrics repeat x.
fn extendedDescriptor(allocator: Allocator, kind: Descriptor, text: []const u8) Allocator.Error!?[]u8 {
    var stream = Stream.init(text);
    if (kind == .named_instance or kind == .language_override) {
        const keyword = if (kind == .named_instance) "auto" else "normal";
        if (ident(stream.peek(), keyword)) return oneKeyword(allocator, &stream, &.{keyword});
        const token = stream.next();
        if (token.token_type != .string or !stream.atEnd()) return null;
        const decoded = try css.tokenizer.decode(allocator, token.stringContents());
        defer allocator.free(decoded);
        var out: std.ArrayList(u8) = .empty;
        defer out.deinit(allocator);
        try values.appendString(decoded, &out, allocator);
        return try out.toOwnedSlice(allocator);
    }
    if (kind == .size and ident(stream.peek(), "auto")) return oneKeyword(allocator, &stream, &.{"auto"});
    const line_metric = kind == .ascent_override or kind == .descent_override or kind == .line_gap_override;
    const signed = kind == .superscript_position_override or kind == .subscript_position_override or kind == .size;
    const keyword_allowed = kind != .size and kind != .size_adjust;
    var items: [2]Numeric = undefined;
    var count: usize = 0;
    while (!stream.atEnd()) {
        if (count == 2 or (count == 1 and kind == .size_adjust)) return null;
        const token = stream.next();
        const item: Numeric = if (keyword_allowed and ident(token, "normal"))
            .{ .value = 0, .keyword = "normal" }
        else if (keyword_allowed and !line_metric and ident(token, "from-font"))
            .{ .value = 0, .keyword = "from-font" }
        else blk: {
            if (token.token_type != (if (kind == .size) css.TokenType.number else .percentage)) return null;
            const n = token.numeric_value orelse return null;
            if (!std.math.isFinite(n) or (!signed and n < 0)) return null;
            break :blk .{ .value = n, .suffix = if (kind == .size) "" else "%" };
        };
        items[count] = item;
        count += 1;
    }
    if (count == 0) return null;
    if (count == 2) {
        if (line_metric) {
            if (items[1].keyword) |name| if (std.mem.eql(u8, name, "normal")) {
                count = 1;
            };
        } else if (items[0].value == items[1].value and optionalKeywordEqual(items[0].keyword, items[1].keyword)) count = 1;
    }
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(allocator);
    for (items[0..count], 0..) |item, i| {
        if (i != 0) try out.append(allocator, ' ');
        try item.append(allocator, &out);
    }
    return try out.toOwnedSlice(allocator);
}

fn optionalKeywordEqual(a: ?[]const u8, b: ?[]const u8) bool {
    return if (a) |left| if (b) |right| std.mem.eql(u8, left, right) else false else b == null;
}

const descriptor_names = std.StaticStringMap(Descriptor).initComptime(.{
    .{ "font-family", .family },                                  .{ "font-style", .style },                                            .{ "font-weight", .weight },
    .{ "font-stretch", .stretch },                                .{ "font-width", .stretch },                                          .{ "unicode-range", .unicode_range },
    .{ "font-feature-settings", .feature_settings },              .{ "font-variation-settings", .variation_settings },                  .{ "font-display", .display },
    .{ "ascent-override", .ascent_override },                     .{ "descent-override", .descent_override },                           .{ "line-gap-override", .line_gap_override },
    .{ "font-size", .size },                                      .{ "size-adjust", .size_adjust },                                     .{ "font-named-instance", .named_instance },
    .{ "font-language-override", .language_override },            .{ "superscript-position-override", .superscript_position_override }, .{ "subscript-position-override", .subscript_position_override },
    .{ "superscript-size-override", .superscript_size_override }, .{ "subscript-size-override", .subscript_size_override },
});

const Block = css.declarations.DeclarationBlock;

fn canonicalName(name: []const u8, buffer: *[64]u8) ?[]const u8 {
    if (name.len > buffer.len) return null;
    const lowered = std.ascii.lowerString(buffer[0..name.len], name);
    // The legacy alias is one descriptor, not two cascade candidates.
    return if (std.mem.eql(u8, lowered, "font-width")) "font-stretch" else lowered;
}

fn descriptorIndex(block: *const Block, name: []const u8) ?usize {
    var buffer: [64]u8 = undefined;
    const canonical = canonicalName(name, &buffer) orelse return null;
    for (block.entries.items, 0..) |entry, i| {
        if (std.mem.eql(u8, entry.name(), canonical)) return i;
    }
    return null;
}

pub fn descriptorValue(block: *const Block, name: []const u8) []const u8 {
    const index = descriptorIndex(block, name) orelse return "";
    return switch (block.entries.items[index]) {
        .unparsed => |entry| entry.value,
        .typed, .custom => "",
    };
}

/// CSSOM set/remove descriptor. Empty values remove before priority
/// validation, as setProperty step 3 specifies. @font-face has no important
/// descriptors (CSS Syntax's at-rule declaration context).
pub fn setDescriptor(block: *Block, name: []const u8, text: []const u8, priority: []const u8) Allocator.Error!bool {
    var buffer: [64]u8 = undefined;
    const canonical = canonicalName(name, &buffer) orelse return false;
    const is_source = std.mem.eql(u8, canonical, "src");
    const kind = descriptor_names.get(canonical);
    if (!is_source and kind == null) return false;
    if (text.len == 0) {
        const index = descriptorIndex(block, canonical) orelse return false;
        const entry = block.entries.orderedRemove(index).unparsed;
        block.allocator.free(entry.name);
        block.allocator.free(entry.value);
        return true;
    }
    if (priority.len != 0) return false;
    const value = if (is_source) blk: {
        var sources = (try parseSources(block.allocator, text)) orelse return false;
        defer sources.deinit();
        break :blk try block.allocator.dupe(u8, sources.serialized);
    } else (try parseDescriptor(block.allocator, kind.?, text)) orelse return false;
    return setCanonicalDescriptor(block, canonical, value);
}

/// Takes value even on failure. Existing entries change only after all
/// fallible work for that entry has succeeded.
fn setCanonicalDescriptor(block: *Block, canonical: []const u8, value: []u8) Allocator.Error!bool {
    var owned = true;
    defer if (owned) block.allocator.free(value);
    if (descriptorIndex(block, canonical)) |index| {
        const entry = &block.entries.items[index].unparsed;
        if (std.mem.eql(u8, entry.value, value)) return false;
        block.allocator.free(entry.value);
        entry.value = value;
        owned = false;
        return true;
    }
    const owned_name = try block.allocator.dupe(u8, canonical);
    errdefer block.allocator.free(owned_name);
    try block.entries.append(block.allocator, .{ .unparsed = .{ .name = owned_name, .value = value, .important = false } });
    owned = false;
    return true;
}

pub fn descriptorsFromDeclarations(allocator: Allocator, declarations: []const css.rules.Declaration) Allocator.Error!Block {
    var block = Block.init(allocator);
    errdefer block.deinit();
    for (declarations) |declaration| {
        if (declaration.important) continue;
        _ = try setDescriptor(&block, declaration.name, declaration.value, "");
    }
    return block;
}

pub fn descriptorBlock(allocator: Allocator, text: []const u8) Allocator.Error!Block {
    const declarations = try css.rules.parseDeclarationList(allocator, text);
    defer css.rules.freeDeclarationList(allocator, declarations);
    return descriptorsFromDeclarations(allocator, declarations);
}

pub fn setDescriptorText(block: *Block, text: []const u8) Allocator.Error!void {
    const replacement = try descriptorBlock(block.allocator, text);
    block.deinit();
    block.* = replacement;
}

/// CSS Fonts 4 §4.3 and CSS Values 4 §4.5.4: a rule owns the ordered
/// sources and their immutable declaring context, independently of its
/// mutable parent-sheet back link. No parsing operation starts a fetch.
pub const FontRule = struct {
    block: Block,
    sources: ?Sources = null,
    connections: std.ArrayList(InstanceLink) = .empty,
    // A parsed rule has no runtime connection. Install this only when a
    // Face connects, keeping native-only stylesheet destruction independent
    // of the engine (Q52); the callback still uses the engine protocol.
    disconnect_face: ?*const fn (*Face) void = null,

    /// A face retains an independent snapshot even after its stylesheet or
    /// source connection ends (Font Loading 3 §2.3). Preserve the already
    /// resolved source provenance; never resolve URLs while cloning.
    pub fn clone(self: *const FontRule, allocator: Allocator) Allocator.Error!FontRule {
        var copy: FontRule = .{ .block = Block.init(allocator) };
        errdefer copy.deinit();
        for (self.block.entries.items) |entry| switch (entry) {
            .unparsed => |descriptor| {
                _ = try setCanonicalDescriptor(&copy.block, descriptor.name, try allocator.dupe(u8, descriptor.value));
            },
            // A descriptor block holds descriptors only (setDescriptor).
            .typed, .custom => unreachable,
        };
        if (self.sources) |*sources| copy.sources = try cloneSources(allocator, sources);
        return copy;
    }

    pub fn deinit(self: *FontRule) void {
        // Every connected Face owns a Rule ref, so the rule cannot reach
        // its final unref while one of these weak links is still live.
        std.debug.assert(self.connections.items.len == 0);
        self.connections.deinit(self.block.allocator);
        if (self.sources) |*sources| sources.deinit();
        self.block.deinit();
    }

    pub fn fromDeclarations(options: css.properties.ParseOptions, declarations: []const css.rules.Declaration) Allocator.Error!FontRule {
        var result: FontRule = .{ .block = Block.init(options.allocator) };
        errdefer result.deinit();
        for (declarations) |declaration| {
            if (declaration.important) continue;
            _ = try result.setProperty(options, declaration.name, declaration.value, "");
        }
        return result;
    }

    pub fn fromText(options: css.properties.ParseOptions, text: []const u8) Allocator.Error!FontRule {
        const declarations = try css.rules.parseDeclarationList(options.allocator, text);
        defer css.rules.freeDeclarationList(options.allocator, declarations);
        return fromDeclarations(options, declarations);
    }

    pub fn setCssText(self: *FontRule, options: css.properties.ParseOptions, text: []const u8) Allocator.Error!void {
        var owned_options = options;
        owned_options.allocator = self.block.allocator;
        var replacement = try fromText(owned_options, text);
        errdefer replacement.deinit();
        try self.replaceWith(replacement);
    }

    pub fn setProperty(self: *FontRule, options: css.properties.ParseOptions, name: []const u8, text: []const u8, priority: []const u8) Allocator.Error!bool {
        if (self.connections.items.len == 0) return self.setPropertyRaw(options, name, text, priority);
        var replacement = try self.clone(self.block.allocator);
        var owned = true;
        defer if (owned) replacement.deinit();
        if (!try replacement.setPropertyRaw(options, name, text, priority)) return false;
        try self.replaceWith(replacement);
        owned = false;
        return true;
    }

    fn setPropertyRaw(self: *FontRule, options: css.properties.ParseOptions, name: []const u8, text: []const u8, priority: []const u8) Allocator.Error!bool {
        var buffer: [64]u8 = undefined;
        const canonical = canonicalName(name, &buffer) orelse return false;
        if (!std.mem.eql(u8, canonical, "src")) return setDescriptor(&self.block, canonical, text, priority);
        if (text.len == 0) {
            const changed = try setDescriptor(&self.block, canonical, text, priority);
            if (changed) {
                if (self.sources) |*sources| sources.deinit();
                self.sources = null;
            }
            return changed;
        }
        if (priority.len != 0) return false;
        const allocator = self.block.allocator;
        var replacement = (try parseSources(allocator, text)) orelse return false;
        var taken = false;
        defer if (!taken) replacement.deinit();
        for (replacement.items) |*source| {
            if (source.kind != .url) continue;
            // Resolve each accepted URL once. Empty and failed URLs stay
            // as invalid entries so fallback ordering is not rewritten.
            const resolved = if (source.value.len != 0) blk: {
                const resolver = options.url_resolver orelse break :blk null;
                break :blk resolver.resolve(resolver.context, allocator, source.value);
            } else null;
            defer if (resolved) |url| allocator.free(url);
            var resource = values.ResourceUrl.describe(source.value, resolved, options.url_resolver != null, options.resource_source, .{ .start = 0, .end = source.url_end });
            // Borrowed here; the clone owns its copy.
            resource.modifiers = source.modifiers;
            source.resource = try resource.clone(allocator, 0);
        }
        const metadata_changed = if (self.sources) |*old| !sourceListsEqual(old, &replacement) else true;
        const changed = try setCanonicalDescriptor(&self.block, "src", try allocator.dupe(u8, replacement.serialized));
        if (!changed and !metadata_changed) return false;
        if (self.sources) |*old| old.deinit();
        self.sources = replacement;
        taken = true;
        return true;
    }

    /// Takes replacement on success only. Stage all face snapshots before
    /// mutating any descriptor, so OOM cannot split two-way reflection.
    fn replaceWith(self: *FontRule, replacement: FontRule) Allocator.Error!void {
        const sources_changed = if (self.sources) |*old|
            if (replacement.sources) |*next| !sourceListsEqual(old, next) else true
        else
            replacement.sources != null;
        if (sources_changed) {
            self.disconnectAll();
            self.deinit();
            self.* = replacement;
            return;
        }
        const Pending = struct { face: InstanceLink, snapshot: FontRule, family: []const u8 };
        var pending: std.ArrayList(Pending) = .empty;
        defer {
            for (pending.items) |*item| {
                item.snapshot.deinit();
                self.block.allocator.free(item.family);
            }
            pending.deinit(self.block.allocator);
        }
        for (self.connections.items) |link| {
            if (!link.isLive()) continue;
            const face = hooks.fontFaceOf(link.instance) orelse continue;
            if (face.css_rule == null or &face.css_rule.?.data.font_face != self) continue;
            var snapshot = try replacement.clone(face.allocator);
            errdefer snapshot.deinit();
            const family = try self.block.allocator.dupe(u8, face.getDescriptor("font-family"));
            errdefer self.block.allocator.free(family);
            try pending.append(self.block.allocator, .{ .face = link, .snapshot = snapshot, .family = family });
        }
        const links = self.connections;
        const disconnect = self.disconnect_face;
        self.connections = .empty;
        self.deinit();
        self.* = replacement;
        self.connections = links;
        self.disconnect_face = disconnect;
        for (pending.items) |*item| {
            if (!item.face.isLive()) continue;
            const face = hooks.fontFaceOf(item.face.instance) orelse continue;
            face.descriptors.deinit();
            face.descriptors = item.snapshot;
            item.snapshot = .{ .block = Block.init(face.allocator) };
            face.descriptorsChanged(item.family);
        }
    }

    fn disconnectAll(self: *FontRule) void {
        const disconnect = self.disconnect_face orelse {
            std.debug.assert(self.connections.items.len == 0);
            return;
        };
        // Keep the containing Rule while dropping the Faces' references.
        var kept: ?*Rule = null;
        for (self.connections.items) |link| if (link.isLive()) {
            const face = hooks.fontFaceOf(link.instance) orelse continue;
            if (face.css_rule) |rule| {
                kept = rule;
                rule.ref();
                break;
            }
        };
        defer if (kept) |rule| rule.unref();
        while (self.connections.pop()) |link| {
            if (!link.isLive()) continue;
            const face = hooks.fontFaceOf(link.instance) orelse continue;
            if (face.css_rule) |rule| if (&rule.data.font_face == self) disconnect(face);
        }
    }
};

/// Font-only lifecycle walk. Existing CSSOM parent links keep their own
/// semantics; no rule is parsed or face created on removal/teardown.
/// `rules` leave together: a layout is told of all of their families at once.
pub fn disconnectRules(rules: []const *Rule) void {
    var leaving: Leaving = .{};
    defer leaving.end();
    for (rules) |rule| leaving.disconnect(rule);
}

const Leaving = struct {
    /// The sets that tell their layouts at the end. (A rule's faces are in the set of its document. A third set would tell of each by itself.)
    sets: [2]InstanceLink = undefined,
    len: u8 = 0,

    fn disconnect(self: *Leaving, rule: *Rule) void {
        rule.ref();
        defer rule.unref();
        if (rule.data == .font_face) {
            for (rule.data.font_face.connections.items) |link| self.holdNewsOf(link);
            rule.data.font_face.disconnectAll();
        }
        if (rule.children()) |children| for (children.items) |child| self.disconnect(child);
        if (rule.data == .import) if (rule.data.import.child) |sheet| {
            if (sheet.rules) |rules| for (rules.items) |child| self.disconnect(child);
        };
    }

    fn holdNewsOf(self: *Leaving, face: InstanceLink) void {
        const its = (if (face.isLive()) hooks.fontFaceOf(face.instance) else null) orelse return;
        for (its.memberships.items) |link| {
            for (self.sets[0..self.len]) |known| {
                if (known.instance == link.instance and known.generation == link.generation) break;
            } else {
                if (self.len == self.sets.len or !link.isLive()) continue;
                const set = hooks.fontSetOf(link.instance) orelse continue;
                set.holdNews();
                self.sets[self.len] = link;
                self.len += 1;
            }
        }
    }

    fn end(self: *Leaving) void {
        for (self.sets[0..self.len]) |link| if (link.isLive()) if (hooks.fontSetOf(link.instance)) |set| set.tellNews();
    }
};

/// Font Loading 3 §2.3: removing a sheet from its document disconnects
/// its existing faces immediately, even if it is re-adopted in this task.
/// Shadow adoption is separate from the document font source (Q37).
/// `previous`: the sheets of the list that the change was in; `now`: those that it
/// left there, and those that came.
pub fn adoptedSheetsChanged(owner: *runtime.Instance, previous: []const *@import("sheet.zig").SheetRecord, now: [2][]const *@import("sheet.zig").SheetRecord) void {
    const node = @import("../instance_bridge.zig").getNodeBase(owner) orelse return;
    if (node.node_type != @import("../node_base.zig").NodeBase.DOCUMENT_NODE) return;
    // The teardown hold the walk needs, taken at the first sheet that left
    // with a face (GitHub #659: every set paid it).
    var hold: ?engine.TeardownHold = null;
    defer if (hold) |h| h.release();
    var leaving: Leaving = .{};
    defer leaving.end();
    for (previous) |sheet| {
        // This path neither parses a lazy sheet nor creates a FontFace.
        const rules = sheet.rules orelse continue;
        // A sheet with no @font-face keeps that answer (GitHub #678: each rule
        // of each sheet that left was asked, 130 instructions).
        if (rules.items.len == 0 or !sheet.mayLoad()) continue;
        if (for (now) |some| (if (std.mem.indexOfScalar(*@import("sheet.zig").SheetRecord, some, sheet) != null) break true) else false) continue;
        if (hold == null) hold = engine.holdTeardowns(owner.ctx);
        for (rules.items) |rule| leaving.disconnect(rule);
    }
}

fn sourceListsEqual(a: *const Sources, b: *const Sources) bool {
    if (a.items.len != b.items.len) return false;
    for (a.items, b.items) |left, right| {
        if (left.kind != right.kind or !std.mem.eql(u8, left.serialized, right.serialized)) return false;
        if (left.resource) |resource| {
            if (right.resource) |other| {
                if (!resource.eql(other)) return false;
            } else return false;
        } else if (right.resource != null) return false;
    }
    return true;
}

/// CSS Fonts 4 §5.2: a variable face represents every value in each range.
/// The caller assembles one family, then handles unicode-range/composite
/// ordering and font data coverage after these three axes are narrowed.
pub const MatchRange = struct {
    first: f64,
    last: f64,

    pub fn low(self: MatchRange) f64 {
        return @min(self.first, self.last);
    }
    pub fn high(self: MatchRange) f64 {
        return @max(self.first, self.last);
    }
    fn contains(self: MatchRange, value: f64) bool {
        return self.low() <= value and value <= self.high();
    }
};
pub const MatchStyle = struct {
    axis: enum { oblique, italic } = .oblique,
    range: MatchRange = .{ .first = 0, .last = 0 },
};
pub const MatchFace = struct {
    width: MatchRange = .{ .first = 100, .last = 100 },
    style: MatchStyle = .{},
    weight: MatchRange = .{ .first = 400, .last = 400 },
};
pub const MatchRequest = struct {
    width: f64 = 100,
    style: enum { normal, italic, oblique } = .normal,
    angle: f64 = 14,
    weight: f64 = 400,
};

const MatchRank = struct {
    stage: u8 = std.math.maxInt(u8),
    distance: f64 = 0,

    fn before(self: MatchRank, other: MatchRank) bool {
        return self.stage < other.stage or (self.stage == other.stage and self.distance < other.distance);
    }
    fn eql(self: MatchRank, other: MatchRank) bool {
        return self.stage == other.stage and self.distance == other.distance;
    }
};

fn widthRank(range: MatchRange, desired: f64) MatchRank {
    if (range.contains(desired)) return .{ .stage = 0 };
    const below = range.high() < desired;
    return .{
        .stage = if (below == (desired <= 100)) 1 else 2,
        .distance = if (below) desired - range.high() else range.low() - desired,
    };
}

fn weightRank(range: MatchRange, desired: f64) MatchRank {
    if (range.contains(desired)) return .{ .stage = 0 };
    const below = range.high() < desired;
    if (desired >= 400 and desired <= 500) {
        if (!below and range.low() <= 500) return .{ .stage = 1, .distance = range.low() - desired };
        return .{ .stage = if (below) 2 else 3, .distance = if (below) desired - range.high() else range.low() - 500 };
    }
    return .{
        .stage = if (below == (desired < 400)) 1 else 2,
        .distance = if (below) desired - range.high() else range.low() - desired,
    };
}

const StyleSegment = struct {
    axis: @FieldType(MatchStyle, "axis"),
    low: f64,
    high: f64,
    ascending: bool,
    low_open: bool = false,
    high_open: bool = false,

    fn distance(self: StyleSegment, style: MatchStyle) ?f64 {
        if (style.axis != self.axis) return null;
        const low = @max(style.range.low(), self.low);
        const high = @min(style.range.high(), self.high);
        if (low > high) return null;
        if ((self.low_open and high <= self.low) or (self.high_open and low >= self.high)) return null;
        return if (self.ascending) low - self.low else self.high - high;
    }
};

fn styleRank(face: MatchStyle, request: MatchRequest) MatchRank {
    // CSS Fonts 4 §5.2 step 4.2: negative oblique angles reflect both
    // axes and all search directions, rather than using absolute distance.
    const negative = request.style == .oblique and request.angle < 0;
    const style = if (negative) MatchStyle{
        .axis = face.axis,
        .range = .{ .first = -face.range.high(), .last = -face.range.low() },
    } else face;
    const angle = @abs(request.angle);
    const infinity = std.math.inf(f64);
    if (request.style == .normal) {
        const segments = [_]StyleSegment{
            .{ .axis = .oblique, .low = 0, .high = infinity, .ascending = true },
            .{ .axis = .italic, .low = 0, .high = infinity, .ascending = true },
            .{ .axis = .oblique, .low = -infinity, .high = 0, .high_open = true, .ascending = false },
            .{ .axis = .italic, .low = -infinity, .high = 0, .high_open = true, .ascending = false },
        };
        for (segments, 0..) |segment, i| {
            if (segment.distance(style)) |distance| return .{ .stage = @intCast(i), .distance = distance };
        }
        return .{};
    }
    const primary: @FieldType(MatchStyle, "axis") = if (request.style == .italic) .italic else .oblique;
    const secondary: @FieldType(MatchStyle, "axis") = if (primary == .italic) .oblique else .italic;
    const desired: f64 = if (request.style == .italic) 1 else angle;
    const fallback: f64 = if (request.style == .italic) 11 else 1;
    if (style.axis == primary and style.range.contains(desired)) return .{ .stage = 0 };
    const ascending_first = request.style == .italic or angle >= 11;
    const primary_up = StyleSegment{ .axis = primary, .low = desired, .high = infinity, .ascending = true, .low_open = desired == 0 };
    const primary_down = StyleSegment{ .axis = primary, .low = 0, .high = desired, .ascending = false, .low_open = true };
    // CSS Fonts 4 §5.2's small-oblique step 4 says <1 then >1, omitting
    // exactly italic=1. Include that boundary (liaison Q24): WebKit's
    // FontSelectionAlgorithm::styleDistance and Blink's StyleDistance
    // retain an italic-only family rather than eliminating its only face.
    // The negative-angle reflection above includes the mirrored boundary.
    const secondary_up = StyleSegment{ .axis = secondary, .low = fallback, .high = infinity, .ascending = true };
    const secondary_down = StyleSegment{ .axis = secondary, .low = 0, .high = fallback, .ascending = false, .low_open = true, .high_open = !ascending_first };
    const segments = [_]StyleSegment{
        if (ascending_first) primary_up else primary_down,
        if (ascending_first) primary_down else primary_up,
        if (ascending_first) secondary_up else secondary_down,
        if (ascending_first) secondary_down else secondary_up,
        .{ .axis = primary, .low = -infinity, .high = 0, .ascending = false },
        .{ .axis = secondary, .low = -infinity, .high = 0, .ascending = false },
    };
    for (segments, 1..) |segment, i| {
        if (segment.distance(style)) |distance| return .{ .stage = @intCast(i), .distance = distance };
    }
    return .{};
}

/// Returns owned indices in original order. Equal choices all survive so
/// composite faces can later intersect the text's Unicode ranges. Families
/// have already been matched with infra.unicode_case.eqlFold (§5.1).
pub fn matchFaces(allocator: Allocator, faces: []const MatchFace, request: MatchRequest) Allocator.Error![]usize {
    var selected: std.ArrayList(usize) = .empty;
    errdefer selected.deinit(allocator);
    try selected.ensureTotalCapacity(allocator, faces.len);
    for (faces, 0..) |_, index| selected.appendAssumeCapacity(index);
    selected.items.len = narrow(faces, selected.items, request).len;
    return selected.toOwnedSlice(allocator);
}

/// Those of `among`, which are places in `faces`, that `request` chooses, in their order and at the beginning of `among`.
fn narrow(faces: []const MatchFace, among: []usize, request: MatchRequest) []usize {
    var selected = among;
    // CSS Fonts 4 §5.2 step 4: width, style and weight, in that order.
    inline for (.{ "width", "style", "weight" }) |axis| {
        var best = MatchRank{};
        for (selected) |index| {
            const rank = if (comptime std.mem.eql(u8, axis, "width")) widthRank(faces[index].width, request.width) else if (comptime std.mem.eql(u8, axis, "style")) styleRank(faces[index].style, request) else weightRank(faces[index].weight, request.weight);
            if (rank.before(best)) best = rank;
        }
        var retained: usize = 0;
        for (selected) |index| {
            const rank = if (comptime std.mem.eql(u8, axis, "width")) widthRank(faces[index].width, request.width) else if (comptime std.mem.eql(u8, axis, "style")) styleRank(faces[index].style, request) else weightRank(faces[index].weight, request.weight);
            if (best.stage != std.math.maxInt(u8) and rank.eql(best)) {
                selected[retained] = index;
                retained += 1;
            }
        }
        selected = selected[0..retained];
    }
    return selected;
}

/// Decoded family names and descriptors, borrowed for a single selection.
/// The CSS font shorthand parser supplies one family at a time; this helper
/// neither reparses its grammar nor substitutes a system font for it.
pub const FamilyFace = struct {
    family: []const u8,
    matching: MatchFace = .{},
    ranges: []const UnicodeRange = &.{.{ .first = 0, .last = 0x10ffff }},
};

pub const FamilyMatch = struct {
    /// Owned indices into the caller's faces, in their original order.
    indices: []usize,
    /// Font Loading 3 §3.1 step 7, before text/range filtering.
    found_faces: bool,
};

/// Font Loading3 §3.1 step 1: parse and absolutize through the existing
/// FontRequest owner. Null means invalid syntax, never unavailable metrics.
pub fn matchFontForText(options: css.font_request.Options, faces: []const FamilyFace, font: []const u8, text: []const u8) Allocator.Error!?FamilyMatch {
    var request = try css.font_request.parseForFontLoading(options, font) orelse return null;
    defer request.deinit();
    return try matchParsedFontForText(options.allocator, faces, &request, text);
}

/// The read-only consumer of a parsed request (row131 Q14/Q38/Q39).
/// Unknown axes use initial matching values without changing the request;
/// size and line-height are irrelevant to face selection.
pub fn matchParsedFontForText(allocator: Allocator, faces: []const FamilyFace, parsed: *const css.font_request.FontLoadingResult, text: []const u8) Allocator.Error!FamilyMatch {
    var request: MatchRequest = .{};
    const families = switch (parsed.*) {
        .resolved => |value| blk: {
            request.weight = value.weight;
            request.width = value.stretch_pct;
            switch (value.style) {
                .normal => {},
                .italic => request.style = .italic,
                .oblique => |angle| {
                    request.style = .oblique;
                    request.angle = angle;
                },
            }
            break :blk value.families;
        },
        .accepted_unavailable => |value| blk: {
            request.weight = value.weight orelse 400;
            request.width = value.stretch_pct orelse 100;
            switch (value.style) {
                .normal => {},
                .italic => request.style = .italic,
                .oblique => |angle| if (angle) |known| {
                    request.style = .oblique;
                    request.angle = known;
                },
            }
            break :blk value.families;
        },
    };
    var selected: std.ArrayList(usize) = .empty;
    errdefer selected.deinit(allocator);
    var found = false;
    // §3.1 steps 5–9: requested-family order, including duplicates (Q24).
    // Each existing family matcher narrows axes before Unicode coverage.
    for (families) |family| switch (family) {
        .generic => {},
        .named => |named| {
            const matched = try matchFamilyForText(allocator, faces, named.name, request, text);
            defer allocator.free(matched.indices);
            found = found or matched.found_faces;
            try selected.appendSlice(allocator, matched.indices);
        },
    };
    return .{ .indices = try selected.toOwnedSlice(allocator), .found_faces = found };
}

/// Font Loading 3 §3.1 steps 6–9 for ONE already-decoded family. Narrow
/// the numeric axes before intersecting unicode-range: an uncovered text
/// must not select a different weight or style. Blink FontFaceSet::load
/// and Gecko FontFaceSetImpl::FindMatchingFontFaces follow this ordering.
pub fn matchFamilyForText(allocator: Allocator, faces: []const FamilyFace, family: []const u8, request: MatchRequest, text: []const u8) Allocator.Error!FamilyMatch {
    var matches: std.ArrayList(MatchFace) = .empty;
    defer matches.deinit(allocator);
    var original_indices: std.ArrayList(usize) = .empty;
    defer original_indices.deinit(allocator);
    for (faces, 0..) |face, index| {
        // CSS Fonts 4 §5.1: full default case folding, without Unicode
        // normalization or locale-specific tailorings.
        if (!@import("infra").unicode_case.eqlFold(face.family, family)) continue;
        try matches.append(allocator, face.matching);
        try original_indices.append(allocator, index);
    }
    const narrowed = try matchFaces(allocator, matches.items, request);
    defer allocator.free(narrowed);
    var selected: std.ArrayList(usize) = .empty;
    errdefer selected.deinit(allocator);
    for (narrowed) |index| {
        const original = original_indices.items[index];
        if (textIntersects(faces[original].ranges, text)) try selected.append(allocator, original);
    }
    return .{ .indices = try selected.toOwnedSlice(allocator), .found_faces = narrowed.len != 0 };
}

/// Decode a family from an already parsed CSS serialization. This is a
/// temporary adapter for current computed longhands (Q58), not a property
/// or shorthand parser. Row119's typed FontRequest replaces it.
fn readFamily(allocator: Allocator, stream: *Stream) Allocator.Error!?struct { name: []u8, generic: bool } {
    const first = stream.next();
    if (first.token_type == .string) {
        return .{ .name = try css.tokenizer.decode(allocator, first.stringContents()), .generic = false };
    }
    if (first.token_type != .ident) return null;
    var name: std.ArrayList(u8) = .empty;
    errdefer name.deinit(allocator);
    var token = first;
    var words: usize = 0;
    while (true) {
        const decoded = try css.tokenizer.decode(allocator, token.value);
        defer allocator.free(decoded);
        if (words != 0) try name.append(allocator, ' ');
        try name.appendSlice(allocator, decoded);
        words += 1;
        if (stream.peek().token_type != .ident) break;
        token = stream.next();
    }
    const generic = words == 1 and css.properties.isGenericFamily(name.items);
    return .{ .name = try name.toOwnedSlice(allocator), .generic = generic };
}

fn normalizeStretchCalculation(expression: *const css.math_values.Expression, known: f64) f64 {
    // Values 4 §10.9.2 / §10.12: censor only the top-level known result.
    // https://drafts.csswg.org/css-values-4/#calc-ieee
    // https://drafts.csswg.org/css-values-4/#calc-range
    // 1. NaN becomes zero. It is known, not unavailable context.
    var result = if (std.math.isNan(known)) 0 else known;
    // 2. Clamp to this expression's grammar, including infinite results.
    result = std.math.clamp(result, expression.grammar.minimum, expression.grammar.maximum);
    // 3. Signed zero cannot escape a top-level calculation.
    if (result == 0) result = 0;
    return result;
}

fn matchingStretchValue(endpoint: StretchEndpoint) ?f64 {
    return switch (endpoint) {
        .literal => |value| value.value,
        .calculation => |value| blk: {
            const expression = value.calculation;
            const number = expression.knownNumber() orelse break :blk null;
            if (number.unit != .percent) break :blk null;
            break :blk normalizeStretchCalculation(expression, number.value);
        },
    };
}

fn matchingRange(allocator: Allocator, text: []const u8, kind: Descriptor, initial: f64) Allocator.Error!MatchRange {
    var stream = Stream.init(text);
    if (kind == .stretch) {
        const automatic: MatchRange = .{ .first = initial, .last = initial };
        // Q66: Gecko FontWidthRange::compute / Percentage::resolve reduce
        // context-free endpoints only. Servo_FontFaceRule_GetFontWidth and
        // FontFaceImpl::GetAttributesFromRule leave auto-width intact when
        // either endpoint is unavailable; never keep a partial first bound.
        // https://github.com/mozilla-firefox/firefox/blob/main/servo/components/style/font_face.rs#L372
        // https://github.com/mozilla-firefox/firefox/blob/main/servo/components/style/values/specified/percentage.rs#L184
        // https://github.com/mozilla-firefox/firefox/blob/main/servo/ports/geckolib/glue.rs#L3810
        // https://github.com/mozilla-firefox/firefox/blob/main/layout/style/FontFaceImpl.cpp#L639
        const first = try StretchEndpoint.consume(allocator, &stream) orelse return automatic;
        defer first.release();
        const first_value = matchingStretchValue(first) orelse return automatic;
        var last_value = first_value;
        if (!stream.atEnd()) {
            const last = try StretchEndpoint.consume(allocator, &stream) orelse return automatic;
            defer last.release();
            last_value = matchingStretchValue(last) orelse return automatic;
        }
        // Fonts 4 §4.4: sort the computed range, preserving specified text.
        return .{ .first = @min(first_value, last_value), .last = @max(first_value, last_value) };
    }
    const first = numeric(stream.next(), kind) orelse return .{ .first = initial, .last = initial };
    const last = if (stream.atEnd()) first else numeric(stream.next(), kind) orelse first;
    return .{ .first = first.value, .last = last.value };
}

/// Borrow canonical descriptors for synchronous face matching. Missing axes
/// use their normal matching values; the returned record retains no input.
pub fn matchingDescriptors(allocator: Allocator, block: *const Block) Allocator.Error!MatchFace {
    var result: MatchFace = .{
        .width = try matchingRange(allocator, descriptorValue(block, "font-stretch"), .stretch, 100),
        .weight = try matchingRange(allocator, descriptorValue(block, "font-weight"), .weight, 400),
    };
    var stream = Stream.init(descriptorValue(block, "font-style"));
    const token = stream.next();
    if (ident(token, "italic")) {
        result.style = .{ .axis = .italic, .range = .{ .first = 1, .last = 1 } };
    } else if (ident(token, "oblique")) {
        const first = if (stream.atEnd()) Numeric{ .value = 14 } else numeric(stream.next(), .style) orelse Numeric{ .value = 14 };
        const last = if (stream.atEnd()) first else numeric(stream.next(), .style) orelse first;
        result.style.range = .{ .first = first.value, .last = last.value };
    }
    // Fonts 4 §4.4: auto selects as normal on all three axes.
    return result;
}

/// How often the descriptors of a face were read, for what the face says of itself to whoever looks for the face of a text. A
/// Browser's count, which a Debug build keeps (runtime.BrowserScope) and no other.
pub const DescriptorReads = struct {
    count: if (counts) u64 else void = if (counts) 0 else {},

    const counts = @import("builtin").mode == .debug;

    pub fn init(_: Allocator) DescriptorReads {
        return .{};
    }

    pub fn deinit(_: *DescriptorReads) void {}

    fn note(set: *const Set) void {
        // A worker shares its Browser's scope, and not the thread that the count is of.
        if (comptime counts) if (set.realm.isWindow()) {
            (runtime.BrowserScope.ofInstance(set.owner).of(DescriptorReads) catch return).count += 1;
        };
    }

    /// `scope`'s count so far; 0 outside Debug.
    pub fn read(scope: *runtime.BrowserScope) u64 {
        if (comptime !counts) return 0;
        return if (scope.existing(DescriptorReads)) |self| self.count else 0;
    }
};

/// Whether this build reads what a set keeps of its faces again whenever it is used, and fails where they say something else.
const audits = @import("builtin").mode == .debug;

/// What the faces of a set say of themselves, read from their descriptors once: it stands until one of them comes, goes, takes
/// another place or is described otherwise (`Set.forgetDescribed`). A font service gives a family one face for each weight and each
/// part of it, 50 to 70 for two families, and each frame that shows another text or style asks which of them it needs (GitHub
/// #1024). Blink keeps the same for a family, by its axes and then by its ranges (FontFaceCache's SegmentedFaces,
/// CSSSegmentedFontFace); read for the design.
///
/// Every member that is live is in it, one that failed too: Font Loading3 §3.1 step 4 looks among all of them (row131 Q27, Blink and
/// Gecko), and rendering leaves out what cannot be had (`choose`).
pub const Described = struct {
    arena: std.heap.ArenaAllocator,
    /// `Set.faces_version` when they were read.
    version: u64,
    /// The faces that have a family and ranges, in the set's order, and beside each whose it is, borrowed as a member's is, and
    /// whether no text has it (`Face.isOut`).
    faces: []const FamilyFace = &.{},
    links: []const InstanceLink = &.{},
    failed: []bool = &.{},
    families: []const Family = &.{},
    /// No face is left that is new to the texts: none ever is again, for as long as this stands.
    all_asked: bool = false,
    /// One of them is of another realm than the set's, which may end before the set and says nothing to it then (`stands`).
    of_other_realms: bool = false,
    /// Room for one search, a place for each face in either.
    room: [2][]usize = .{ &.{}, &.{} },
    marks: []bool = &.{},

    const Family = struct {
        name: []const u8,
        /// Its faces by their places in `faces`, in order, and which of `variants` each is.
        places: std.ArrayList(usize) = .empty,
        variant_of: std.ArrayList(usize) = .empty,
        /// The widths, styles and weights that it comes in. The faces of one are a composite face (CSS Fonts 4 §5.2 step 5),
        /// among which a character chooses by its ranges.
        variants: std.ArrayList(MatchFace) = .empty,
    };

    fn of(set: *Set, counted: bool) Allocator.Error!*Described {
        const self = try set.allocator.create(Described);
        self.* = .{ .arena = .init(set.allocator), .version = set.faces_version };
        errdefer self.destroy(set.allocator);
        const arena = self.arena.allocator();
        const members = set.members.items;
        var faces: std.ArrayList(FamilyFace) = try .initCapacity(arena, members.len);
        var links: std.ArrayList(InstanceLink) = try .initCapacity(arena, members.len);
        var failed: std.ArrayList(bool) = try .initCapacity(arena, members.len);
        for (members) |member| {
            if (!member.face.isLive()) continue;
            const face = hooks.fontFaceOf(member.face.instance) orelse continue;
            if (face.isGone()) continue;
            if (counted) DescriptorReads.note(set);
            var stream = Stream.init(face.getDescriptor("font-family"));
            const family = try readFamily(arena, &stream) orelse continue;
            const ranges = try parseUnicodeRanges(arena, face.getDescriptor("unicode-range")) orelse continue;
            faces.appendAssumeCapacity(.{ .family = family.name, .ranges = ranges, .matching = try matchingDescriptors(set.allocator, &face.descriptors.block) });
            links.appendAssumeCapacity(member.face);
            if (member.face.realm != set.realm) self.of_other_realms = true;
            failed.appendAssumeCapacity(face.isOut());
        }
        self.faces = faces.items;
        self.links = links.items;
        self.failed = failed.items;
        for (&self.room) |*room| room.* = try arena.alloc(usize, faces.items.len);
        self.marks = try arena.alloc(bool, faces.items.len);
        try self.group(arena);
        return self;
    }

    fn destroy(self: *Described, allocator: Allocator) void {
        self.arena.deinit();
        allocator.destroy(self);
    }

    fn group(self: *Described, arena: Allocator) Allocator.Error!void {
        var families: std.ArrayList(Family) = .empty;
        for (self.faces, 0..) |face, place| {
            // Neighbours are mostly of one family.
            const last = families.items.len;
            const at = if (last != 0 and std.mem.eql(u8, families.items[last - 1].name, face.family)) last - 1 else indexIn(families.items, face.family) orelse new: {
                try families.append(arena, .{ .name = face.family });
                break :new last;
            };
            const family = &families.items[at];
            const variant = for (family.variants.items, 0..) |variant, i| {
                if (std.meta.eql(variant, face.matching)) break i;
            } else new: {
                try family.variants.append(arena, face.matching);
                break :new family.variants.items.len - 1;
            };
            try family.places.append(arena, place);
            try family.variant_of.append(arena, variant);
        }
        self.families = families.items;
    }

    pub fn familyNamed(self: *const Described, name: []const u8) ?*const Family {
        return &self.families[indexIn(self.families, name) orelse return null];
    }

    /// The family that is `name` in some case (§5.1). It is mostly written as its rules write it.
    fn indexIn(families: []const Family, name: []const u8) ?usize {
        for (families, 0..) |*family, i| if (std.mem.eql(u8, family.name, name)) return i;
        for (families, 0..) |*family, i| if (sameFamily(family.name, name)) return i;
        return null;
    }

    /// Whether each of its faces is there: the set names one of its own realm for as long as it stands itself, and one that is
    /// retired tells it (`Face.discard`).
    fn stands(self: *const Described) bool {
        if (self.of_other_realms) for (self.links) |link| if (!link.isLive()) return false;
        return true;
    }

    /// The face at `place`, unless it is gone.
    pub fn faceAt(self: *const Described, place: usize) ?*Face {
        const link = self.links[place];
        const face = (if (link.isLive()) hooks.fontFaceOf(link.instance) else null) orelse return null;
        return if (face.isGone()) null else face;
    }

    /// Whether no text has asked for the face at `place`, and one can.
    fn isUnasked(self: *const Described, place: usize) bool {
        if (self.failed[place]) return false;
        const face = self.faceAt(place) orelse return false;
        return face.isNewToTexts();
    }

    /// Whether some face is left that no text asked for. One that was is never again one that was not.
    fn hasUnasked(self: *Described) bool {
        if (self.all_asked) return false;
        for (0..self.faces.len) |place| if (self.isUnasked(place)) return true;
        self.all_asked = true;
        return false;
    }

    /// CSS Fonts 4 §5.2 steps 3 and 4: the faces of `family` that `request` chooses, by their places in the set's order. They
    /// stand until the next search. Step 3: a source that could not be had is not present in the family; one that is still on
    /// its way blocks older composites.
    pub fn choose(self: *Described, family: *const Family, request: MatchRequest) []const usize {
        const variants = family.variants.items;
        const marked = self.marks[0..variants.len];
        @memset(marked, false);
        for (family.places.items, family.variant_of.items) |place, variant| if (!self.failed[place]) {
            marked[variant] = true;
        };
        var count: usize = 0;
        for (marked, 0..) |has_face, variant| if (has_face) {
            self.room[0][count] = variant;
            count += 1;
        };
        const kept = narrow(variants, self.room[0][0..count], request);
        @memset(marked, false);
        for (kept) |variant| marked[variant] = true;
        count = 0;
        for (family.places.items, family.variant_of.items) |place, variant| if (marked[variant] and !self.failed[place]) {
            self.room[1][count] = place;
            count += 1;
        };
        return self.room[1][0..count];
    }

    /// No text has the face `instance` from here on.
    fn noteFailed(self: *Described, instance: *runtime.Instance) void {
        for (self.links, self.failed) |link, *failed| if (link.instance == instance) {
            failed.* = true;
        };
    }

    /// Debug: it is what a read of all faces finds now.
    fn audit(self: *const Described, set: *Set) Allocator.Error!void {
        const fresh = try of(set, false);
        defer fresh.destroy(set.allocator);
        const same = same: {
            if (self.version != fresh.version or self.faces.len != fresh.faces.len) break :same false;
            for (self.faces, fresh.faces, self.links, fresh.links, self.failed, fresh.failed) |face, now, link, its, failed, fails| {
                if (!std.mem.eql(u8, face.family, now.family) or !std.meta.eql(face.matching, now.matching) or face.ranges.len != now.ranges.len) break :same false;
                for (face.ranges, now.ranges) |range, other| if (range.first != other.first or range.last != other.last) break :same false;
                if (link.instance != its.instance or link.generation != its.generation or failed != fails) break :same false;
            }
            break :same true;
        };
        if (!same) invariant.fail(@src(), "the faces of a set say something else of themselves than what is kept of them");
    }
};

fn sameFamily(one: []const u8, other: []const u8) bool {
    return @import("infra").unicode_case.eqlFold(one, other);
}

/// The families that the texts of a set's document name, as they name them: a face of any other is for no text. A look at every text finds them, and each later
/// one adds those of the texts that it looks at, which are all that may name another (resource_loading.State.touch). Blink marks the texts of the family of a
/// face that comes (StyleEngine::FontsNeedUpdate, FontSelector); read for the design.
const NamedFamilies = struct {
    names: std.ArrayList([]const u8) = .empty,
    /// None is missing, for as long as each text that comes is looked at (resource_loading.State.font_interested).
    whole: bool = false,

    /// A page that names more has a family for each element.
    const most = 256;

    fn add(self: *NamedFamilies, allocator: Allocator, name: []const u8) void {
        for (self.names.items) |kept| if (std.mem.eql(u8, kept, name)) return;
        if (self.names.items.len == most) return self.forget(allocator);
        const kept = allocator.dupe(u8, name) catch return self.forget(allocator);
        self.names.append(allocator, kept) catch {
            allocator.free(kept);
            self.forget(allocator);
        };
    }

    fn has(self: *const NamedFamilies, name: []const u8) bool {
        for (self.names.items) |kept| if (sameFamily(kept, name)) return true;
        return false;
    }

    fn forget(self: *NamedFamilies, allocator: Allocator) void {
        self.whole = false;
        for (self.names.items) |name| allocator.free(name);
        self.names.clearRetainingCapacity();
    }

    fn deinit(self: *NamedFamilies, allocator: Allocator) void {
        self.forget(allocator);
        self.names.deinit(allocator);
    }
};

/// One selection of the faces that the rendered texts of a set's document need.
const UsedFonts = struct {
    set: *Set,
    /// Taken out of its set for as long as the selection runs.
    described: *Described,
    /// The lists of families that the texts before this one have, and which of `described` each names. A page has a handful, and nearly every text has its list by
    /// inheritance; most of the names in them are of families that the page has no face for. OWNED by `room`, each list HELD, so that its place in memory is no
    /// other's meanwhile.
    lists: std.ArrayList(List) = .empty,
    /// What the texts before this one asked for: the texts of a page have a handful of fonts. OWNED by `room`.
    chosen: std.ArrayList(Chosen) = .empty,
    room: std.heap.ArenaAllocator,
    /// Whose nodes are looked at; none of a text that is in no node.
    document: ?*runtime.Instance = null,
    /// Every face that is needed was started before (`Which.auditing`).
    auditing: bool = false,
    /// The elements and texts whose lines may end with what is in no text (`selectLineEnds`). OWNED by `room`.
    ends: std.ArrayList(*runtime.Instance) = .empty,
    /// Nothing is asked for: whether a face is needed that nobody asked for (`wouldAsk`).
    asking: ?bool = null,

    const List = struct {
        families: *css.font_family.Families,
        /// Its families that have a face of the page's, in its order, and whether an installed font stands between them. None where it names none of the page's.
        known: []const Known,

        const most = 32;
    };

    const Known = union(enum) {
        /// Of `described`'s.
        family: usize,
        /// One that is installed, or a generic one: it has the letters of `hasEveryFont`.
        installed,
    };

    /// The faces that a request chooses of a list's families, as long as one of them is not asked for.
    const Chosen = struct {
        list: []const Known,
        request: MatchRequest,
        /// By their places in `Described.faces`, as `Described.choose` has them, for each of `list`; none for an installed one.
        faces: []const []const usize,
        /// None of them is left that nobody asked for.
        all_asked: bool = false,
        /// The first available font (CSS Fonts 4 5.1) was looked for.
        has_first: bool = false,
        /// The letters of ASCII, by their numbers, that need nothing that is not there, or were looked at. With the first font there it is all of them for nearly every page, and
        /// its texts are passed over sixteen bytes at a time.
        seen: u128 = 0,
        /// All others that were looked at: nearly every text has the letters of the texts before it.
        others: std.AutoHashMapUnmanaged(u21, void) = .empty,

        /// How much of `text`, from its beginning, is ASCII that needs no look.
        fn past(self: *const Chosen, text: []const u8) usize {
            if (self.seen != std.math.maxInt(u128)) return 0;
            var at: usize = 0;
            while (text.len - at >= 16) : (at += 16) {
                const bytes: @Vector(16, u8) = text[at..][0..16].*;
                if (@reduce(.Max, bytes) >= 0x80) break;
            }
            return at;
        }
    };

    fn deinit(self: *UsedFonts) void {
        self.forgetLists();
        self.room.deinit();
    }

    fn forgetLists(self: *UsedFonts) void {
        for (self.lists.items) |list| list.families.unref();
        self.lists.clearRetainingCapacity();
    }

    /// What a text whose list is `families` looks for its letters in. The room's.
    fn knownIn(self: *UsedFonts, families: *css.font_family.Families) Allocator.Error![]const Known {
        for (self.lists.items) |*list| if (list.families.eql(families)) return list.known;
        const arena = self.room.allocator();
        const document = self.set.liveDocument();
        var known: std.ArrayList(Known) = .empty;
        var past: usize = 0;
        for (families.items) |family| switch (family) {
            // CSS Fonts 4 §5.2 steps 1-3: a quoted generic name is a named reference.
            .named => |named| if (self.familyOf(named.name)) |index| {
                try known.append(arena, .{ .family = index });
                past = known.items.len;
            } else if (document) |its| if (hooks.knowsFamily(its, named.name)) try known.append(arena, .installed),
            .generic => |generic| switch (generic) {
                .serif, .sans_serif, .cursive, .fantasy, .monospace, .system_ui => try known.append(arena, .installed),
                // (No system has all of these.)
                .math, .ui_serif, .ui_sans_serif, .ui_monospace, .ui_rounded => {},
            },
        };
        known.shrinkRetainingCapacity(past);
        if (self.lists.items.len == List.most) self.forgetLists();
        try self.lists.append(arena, .{ .families = families, .known = known.items });
        families.ref();
        return known.items;
    }

    /// Which of `described`'s families a text means by `name`, which the set notes as named.
    fn familyOf(self: *UsedFonts, name: []const u8) ?usize {
        const named = &self.set.named;
        if (!self.auditing) named.add(self.set.allocator, name) else if (named.whole and !named.has(name)) invariant.fail(@src(), "a text names a family that nobody noted: its element was not touched");
        return Described.indexIn(self.described.families, name);
    }

    fn chosenOf(self: *UsedFonts, list: []const Known, request: MatchRequest) Allocator.Error!*Chosen {
        for (self.chosen.items) |*one| if (one.list.ptr == list.ptr and one.list.len == list.len and std.meta.eql(one.request, request)) return one;
        const described = self.described;
        const arena = self.room.allocator();
        const faces = try arena.alloc([]const usize, list.len);
        for (faces, list) |*its, known| its.* = switch (known) {
            .family => |index| try arena.dupe(usize, described.choose(&described.families[index], request)),
            .installed => &.{},
        };
        // (A page that makes a font for each element is asked each time.)
        if (self.chosen.items.len == 64) self.chosen.clearRetainingCapacity();
        try self.chosen.append(arena, .{ .list = list, .request = request, .faces = faces });
        const chosen = &self.chosen.items[self.chosen.items.len - 1];
        self.noteAsked(chosen);
        if (!chosen.all_asked) chosen.seen = ~self.awaiting(chosen);
        return chosen;
    }

    /// The letters of ASCII whose first font is not there yet, as `selectLetter` would find it for each.
    fn awaiting(self: *const UsedFonts, chosen: *const Chosen) u128 {
        const described = self.described;
        var needs: u128 = 0;
        var undecided: u128 = std.math.maxInt(u128);
        for (chosen.list, chosen.faces) |known, places| {
            if (known == .installed) break;
            var i = places.len;
            while (i > 0) {
                i -= 1;
                const face = described.faceAt(places[i]) orelse continue;
                if (face.isOut()) continue;
                var has: u128 = 0;
                for (described.faces[places[i]].ranges) |range| if (range.first < 0x80) {
                    const from = @as(u128, std.math.maxInt(u128)) << @intCast(range.first);
                    has |= if (range.last >= 0x7F) from else from & ~(@as(u128, std.math.maxInt(u128)) << @intCast(range.last + 1));
                };
                if (face.status == .loaded) {
                    undecided &= ~(has & if (face.font) |font| font.ascii else std.math.maxInt(u128));
                } else {
                    needs |= undecided & has;
                    undecided &= ~has;
                }
            }
        }
        // The controls: four of them are shown as a space, and nobody sees the others.
        const controls: u128 = (1 << 0x20) - 1 | 1 << 0x7F;
        const white: u128 = 1 << '\t' | 1 << '\n' | 1 << '\r' | 1 << 0x0C;
        return needs & ~controls | if (needs >> ' ' & 1 != 0) white else 0;
    }

    fn noteAsked(self: *const UsedFonts, chosen: *Chosen) void {
        chosen.all_asked = for (chosen.faces) |faces| {
            const has_unasked = for (faces) |place| {
                if (self.described.isUnasked(place)) break true;
            } else false;
            if (has_unasked) break false;
        } else true;
    }

    /// The faces that what is shown in the element `node` needs: its own texts and generated ones and a control's value, and with
    /// `below` those of everything under it. A host shows its shadow root's texts, and a slot those that are assigned to it.
    fn selectTouched(self: *UsedFonts, selection: ?*ResourceSelection, node: *NodeBase, below: bool) !void {
        if (below) {
            var walk: ShadowIncludingWalk = .init(node);
            while (walk.next()) |each| try self.selectNode(selection, each);
            return;
        }
        try self.selectNode(selection, node);
        try self.selectTextsIn(selection, node);
        if (node.is_shadow_host) if (@import("../tree_helpers.zig").shadowRootForHost(node)) |shadow| try self.selectTextsIn(selection, shadow);
        if (@import("../slot_helpers.zig").slotState(node)) |slot| for (slot.assigned_nodes.items) |link| {
            const assigned = link.get() orelse continue;
            if (assigned.isText()) try self.selectNode(selection, assigned);
        };
    }

    fn selectTextsIn(self: *UsedFonts, selection: ?*ResourceSelection, parent: *NodeBase) !void {
        var child = parent.firstChild();
        while (child) |node| : (child = node.next_sibling) if (node.isText()) try self.selectNode(selection, node);
    }

    /// The faces that the text `node`, or the element `node` for what it generates and for its value, needs.
    fn selectNode(self: *UsedFonts, selection: ?*ResourceSelection, node: *NodeBase) !void {
        if (!node.is_connected) return;
        const instance: *runtime.Instance = @ptrCast(@alignCast(@import("../instance_bridge.zig").getInstance(node) orelse return));
        if (node.isText()) {
            const text = @import("../character_data.zig").dataOf(instance) orelse return;
            if (text.len == 0) return;
            const held = (try @import("engine.zig").fontStyleForText(selection, node)) orelse return;
            defer held.release();
            try self.selectText(held.style, text);
            // (No text is divided by a dictionary: GitHub #2062.)
            if (held.style.get(.hyphenate_character) == .text and std.mem.indexOf(u8, text, "\u{ad}") != null) try self.noteEnds(instance);
            // And the fonts of the first letter and of the first line that it may be on.
            var above = node;
            while (@import("engine.zig").firstTextAbove(above)) |found| {
                above = found.node;
                for ([_][]const u8{ "first-letter", "first-line" }) |pseudo| if (found.has.has(pseudo)) {
                    ResourceSelection.noteRead(selection);
                    const its = (try @import("engine.zig").computedStyle(found.element, pseudo)) orelse continue;
                    defer its.release();
                    try self.selectText(its.style, text);
                };
            }
            return;
        }
        if (node.node_type != NodeBase.ELEMENT_NODE) return;
        try self.selectControl(selection, instance);
        if (@import("engine.zig").mayEndLines(self.document.?, instance)) try self.noteEnds(instance);
        for ([_][]const u8{ "before", "after", "marker" }) |pseudo| {
            // No rule makes it: no box, no text (engine.pseudoMayGenerate). (And a marker without a rule has the font of its item.)
            if (!@import("engine.zig").pseudoMayGenerate(instance, pseudo)) continue;
            ResourceSelection.noteRead(selection);
            const held = (try @import("engine.zig").computedStyle(instance, pseudo)) orelse continue;
            defer held.release();
            const style = held.style;
            if (style.display().box == .none or style.display().box == .contents) continue;
            const content = style.get(.content);
            if (content != .content) {
                if (pseudo[0] == 'm' and try @import("engine.zig").generatedTextSelectsFonts(selection, instance)) switch (@import("generated_text.zig").Marker.of(style)) {
                    .nothing, .bullet, .disclosure => {},
                    .string => |string| try self.selectText(style, string),
                    .number => |number| try self.selectNumber(style, instance, number.style),
                };
                continue;
            }
            // Reads the originating element and its ancestors: the
            // pseudo-element's style stays held across them.
            if (!try @import("engine.zig").generatedTextSelectsFonts(selection, instance)) continue;
            const visual_end = content.content.alternate orelse content.content.items.len;
            for (content.content.items[0..visual_end]) |item| {
                switch (item.kind) {
                    .text => try self.selectText(style, item.text),
                    .counter => try self.selectNumber(style, instance, std.mem.trim(u8, item.text[if (std.mem.lastIndexOfScalar(u8, item.text, ',')) |comma| comma + 1 else 0..], " )")),
                    .quote => try self.selectText(style, "\u{201c}\u{201d}\u{2018}\u{2019}"),
                    else => {},
                }
            }
        }
    }

    fn noteEnds(self: *UsedFonts, node: *runtime.Instance) Allocator.Error!void {
        if (!self.auditing) try self.ends.append(self.room.allocator(), node);
    }

    /// The faces of `text`, which is as it is shown.
    fn selectShown(self: *UsedFonts, style: *const css.computed_style.ComputedStyle, text: []const u8) !void {
        if (text.len != 0) try self.selectLetters(try self.chosenFor(style) orelse return, text);
    }

    /// Whether `selectShown` would ask for a face that nobody has asked for. (A letter that waits for a face is looked at again if that comes without it.)
    fn wouldAsk(self: *UsedFonts, style: *const css.computed_style.ComputedStyle, text: []const u8) !bool {
        if (text.len == 0) return false;
        const chosen = try self.chosenFor(style) orelse return false;
        self.asking = false;
        defer self.asking = null;
        var points = @import("infra").wtf8.codePoints(text);
        while (points.next()) |codepoint| {
            if (codepoint < ' ' or isUnseen(codepoint)) continue;
            try self.selectLetter(chosen, codepoint, .text);
            if (self.asking.?) return true;
        }
        return false;
    }

    /// The faces that a number in the counter style `name` needs: which number it is, only the layout knows. A page's own style has the symbols that its rule says, and
    /// of the others all but those of a script have digits and letters of ASCII.
    fn selectNumber(self: *UsedFonts, style: *const css.computed_style.ComputedStyle, element: *runtime.Instance, name: []const u8) !void {
        try self.selectText(style, "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ-.");
        const engine_mod = @import("engine.zig");
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
        const rule = engine_mod.counterStyleOf(hooks.engineOf(document) orelse return, name, engine_mod.treeScopeOf(element)) orelse return;
        for ([_]css.counter_style_descriptors.Descriptor{ .symbols, .additive_symbols, .prefix, .suffix, .negative, .pad }) |descriptor| try self.selectText(style, rule.get(descriptor));
    }

    /// What a text in `style` looks for its letters in; null where that has no face of the page's, or none that nobody asked for.
    fn chosenFor(self: *UsedFonts, style: *const css.computed_style.ComputedStyle) !?*Chosen {
        // Q167/Q180/Q197: unresolved computed values select no web font.
        const view = css.font_request.fromComputed(style) orelse return null;
        var request = MatchRequest{
            .width = view.stretch_pct,
            .weight = view.weight,
        };
        switch (view.style) {
            .normal => {},
            .italic => request.style = .italic,
            .oblique => |angle| {
                request.style = .oblique;
                request.angle = angle;
            },
        }
        // CSS Fonts 4 §5.2 steps 1–3: preserve family order. (One without a
        // list has the initial value, a generic family.)
        const list = style.get(.font_family);
        if (list != .font_family) return null;
        const known = try self.knownIn(list.font_family);
        if (known.len == 0) return null;
        const chosen = try self.chosenOf(known, request);
        return if (chosen.all_asked) null else chosen;
    }

    fn selectText(self: *UsedFonts, style: *const css.computed_style.ComputedStyle, content: []const u8) !void {
        if (content.len == 0) return;
        const chosen = try self.chosenFor(style) orelse return;
        // What is shown of it has the letters of its case, and small capitals are those of the capitals.
        const transform = style.get(.text_transform);
        const transformed = transform == .text_transform and !transform.text_transform.isNone();
        const variant = style.get(.font_variant_caps);
        const caps = variant == .text and !std.mem.eql(u8, variant.text.bytes, "titling-caps");
        if (!transformed and !caps) return self.selectLetters(chosen, content);
        const allocator = self.set.allocator;
        var shown: @import("../shown_text.zig").Shown = .{};
        defer shown.deinit(allocator);
        if (transformed) try shown.of(allocator, content, transform.text_transform, "", .{});
        const text = if (transformed) shown.text.items else content;
        try self.selectLetters(chosen, text);
        if (!caps or chosen.all_asked) return;
        var capitals: @import("../shown_text.zig").Shown = .{};
        defer capitals.deinit(allocator);
        try capitals.of(allocator, text, .{ .case = .uppercase }, "", .{});
        try self.selectLetters(chosen, capitals.text.items);
    }

    /// CSS Fonts 4 5.3, "cluster matching", letter by letter: each is shown in the first font of the list that has it, and the faces before that one, and it, are
    /// the ones that a text needs. (4.8.1 would let a browser ask for every family that the list names. The three browsers do not: a list goes on with a family for
    /// each script, or with one for the case that the first cannot be had.)
    fn selectLetters(self: *UsedFonts, chosen: *Chosen, text: []const u8) !void {
        // 5.1, the first available font, whose lines the text has: "the first available font ... given the character U+0020", by the ranges alone.
        if (!chosen.has_first) {
            chosen.has_first = true;
            try self.selectLetter(chosen, ' ', .line);
        }
        var points = @import("infra").wtf8.codePoints(text[chosen.past(text)..]);
        while (points.next()) |codepoint| {
            if (codepoint < 0x80) {
                const bit = @as(u128, 1) << @intCast(codepoint);
                if (chosen.seen & bit != 0) continue;
                chosen.seen |= bit;
                switch (codepoint) {
                    '\t', '\n', '\r', 0x0C => try self.selectLetter(chosen, ' ', .text),
                    0...8, 0x0B, 0x0E...0x1F, 0x7F => {},
                    else => try self.selectLetter(chosen, codepoint, .text),
                }
            } else {
                if (isUnseen(codepoint)) continue;
                if ((try chosen.others.getOrPut(self.room.allocator(), codepoint)).found_existing) continue;
                try self.selectLetter(chosen, codepoint, .text);
            }
            if (chosen.all_asked) return;
        }
    }

    /// The faces that `letter` is looked for in, up to the first font that has it. One that is not there yet is the last: it may have it, and nobody shows another font's
    /// before that is known. When it is there and has it not, the texts are looked at again (`Face.lacks`), as they are when it cannot be had.
    fn selectLetter(self: *UsedFonts, chosen: *Chosen, letter: u21, whose: enum { text, line }) !void {
        const described = self.described;
        for (chosen.list, chosen.faces) |known, places| {
            if (known == .installed) {
                if (hasEveryFont(letter)) return;
                continue;
            }
            // Fonts 4 §5.2 step 5: later rules win overlapping composite ranges, and an earlier one has what the later one lacks.
            var i = places.len;
            while (i > 0) {
                i -= 1;
                const place = places[i];
                const covers = for (described.faces[place].ranges) |range| {
                    if (range.contains(letter)) break true;
                } else false;
                if (!covers) continue;
                const face = described.faceAt(place) orelse continue;
                switch (face.status) {
                    .failure => continue,
                    .loaded => if (whose == .line or face.font == null or face.font.?.has(letter)) return else continue,
                    .loading, .unloaded => {
                        if (face.isOut()) continue;
                        if (self.asking != null and face.isNewToTexts()) {
                            self.asking = true;
                            return;
                        }
                        if (face.isNewToTexts()) {
                            if (self.auditing) invariant.fail(@src(), "a text uses a font face that was not asked for: its element was not touched");
                            try face.neededByText();
                            for (self.chosen.items) |*one| if (!one.all_asked) self.noteAsked(one);
                            // It was at hand.
                            if (face.status == .loaded) if (whose == .line or face.font.?.has(letter)) return else continue;
                        }
                    },
                }
                if (whose == .line or chosen.all_asked) return;
                if (self.auditing) {
                    if (!face.awaited.contains(letter)) invariant.fail(@src(), "a letter waits for a font face that does not know of it: its element was not touched");
                } else try face.awaited.put(face.allocator, letter, {});
                return;
            }
        }
    }

    fn selectControl(self: *UsedFonts, selection: ?*ResourceSelection, element: *runtime.Instance) !void {
        const input = element.stateAs(interfaces.HTMLInputElement.State) != null;
        const textarea = element.stateAs(interfaces.HTMLTextAreaElement.State) != null;
        const select = element.stateAs(interfaces.HTMLSelectElement.State) != null;
        if (!input and !textarea and !select) return;
        var kind = if (input) try interfaces.HTMLInputElement.get_type(element) else runtime.DOMString.initEmpty();
        defer kind.deinit(element.ctx.allocator);
        const text_entry = input and (std.mem.eql(u8, kind.asSlice(), "text") or
            std.mem.eql(u8, kind.asSlice(), "search") or std.mem.eql(u8, kind.asSlice(), "url") or
            std.mem.eql(u8, kind.asSlice(), "tel") or std.mem.eql(u8, kind.asSlice(), "email") or
            std.mem.eql(u8, kind.asSlice(), "password"));
        const button = input and (std.mem.eql(u8, kind.asSlice(), "button") or
            std.mem.eql(u8, kind.asSlice(), "submit") or std.mem.eql(u8, kind.asSlice(), "reset"));
        const file = input and std.mem.eql(u8, kind.asSlice(), "file");
        // Q66: numeric/date/range/color/checkable controls await evidence.
        if (input and !text_entry and !button and !file) return;
        const held = (try @import("engine.zig").fontStyleForControl(selection, element)) orelse return;
        defer held.release();
        const style = held.style;
        // Fonts 4 §5.2's first available font uses U+0020, even when no
        // character is displayed. Q62 confirms this for rendered controls.
        try self.selectText(style, " ");
        if (select) {
            // Q62: ALL option text contributes, including unselected options.
            // The ordinary DOM text walk already visits each option's text.
            return;
        }
        const labels = @import("../control_labels.zig");
        if (file) {
            try self.selectText(style, labels.choose_file);
            // Q66: selected filename display belongs to the picker follow-up.
            const files = try interfaces.HTMLInputElement.get_files(element);
            if (files == null or try interfaces.FileList.get_length(files.?) == 0)
                try self.selectText(style, labels.no_file);
            return;
        }
        var value = if (textarea) try interfaces.HTMLTextAreaElement.get_value(element) else try interfaces.HTMLInputElement.get_value(element);
        defer value.deinit(element.ctx.allocator);
        if (button) {
            if (try interfaces.Element.call_hasAttribute(element, .initInterned("value"))) {
                try self.selectText(style, value.asSlice());
            } else if (std.mem.eql(u8, kind.asSlice(), "submit")) {
                try self.selectText(style, labels.submit);
            } else if (std.mem.eql(u8, kind.asSlice(), "reset")) {
                try self.selectText(style, labels.reset);
            }
        } else if (!value.isEmpty()) {
            // HTML 15.5.6 obscures password data. Repeated mask characters
            // select the same face, so match the shared glyph once.
            try self.selectText(style, if (std.mem.eql(u8, kind.asSlice(), "password")) labels.password_mask else value.asSlice());
        } else {
            var placeholder = if (textarea) try interfaces.HTMLTextAreaElement.get_placeholder(element) else try interfaces.HTMLInputElement.get_placeholder(element);
            defer placeholder.deinit(element.ctx.allocator);
            if (!placeholder.isEmpty()) {
                // The control's style stays held across this read of its
                // ::placeholder, which resolves the control again when its
                // style is volatile (a text control's always is: the UA
                // sheet's :autofill).
                const hint = try @import("engine.zig").computedStyle(element, "placeholder");
                defer if (hint) |h| h.release();
                try self.selectText(if (hint) |h| h.style else style, placeholder.asSlice());
            }
        }
    }
};

/// Whether every font that shows a text has `letter`, as far as a page's own fonts behind an installed one go by it: Latin and what stands between its words. For another
/// script, a sign or an emoji they are looked at, for an installed font may not have it. (Chrome 160 asks its font of the system, letter by letter.)
fn hasEveryFont(letter: u21) bool {
    return switch (letter) {
        0...0x24F, 0x2000...0x206F, 0x20AC, 0x2122 => true,
        else => false,
    };
}

/// A character that nobody sees, whatever font has a glyph for it (Unicode's Default_Ignorable_Code_Point, and the controls): no other font is looked for because of it.
/// Chrome 160 and Firefox 162 the same, but for a soft hyphen in Firefox and a control in Chrome. Safari 27.3 asks for the next font of the list for each of them.
fn isUnseen(codepoint: u21) bool {
    return switch (codepoint) {
        0x80...0x9F, 0xAD, 0x34F, 0x61C, 0x115F...0x1160, 0x17B4...0x17B5, 0x180B...0x180F, 0x200B...0x200F, 0x2028...0x202E, 0x2060...0x206F, 0x3164, 0xFE00...0xFE0F, 0xFEFF, 0xFFA0, 0xFFF0...0xFFF8, 0xE0000...0xE0FFF => true,
        else => false,
    };
}

/// CSS Fonts 4 §5.2: discover only fonts needed by rendered text. Read
/// borrowed text through the owning DOM hook, never another impl's state.
/// `selection`: the rendering step's resource selection, if one asks.
///
/// Which texts it reads. `touched`: those of the elements whose style, texts or
/// value are others since the last complete one (resource_loading.State.touch);
/// null for every text. `auditing`: nothing is found that an earlier selection
/// did not find.
pub const Which = struct {
    touched: ?[]const @import("resource_loading.zig").State.Touched = null,
    auditing: bool = false,
};

pub fn selectUsedFonts(set: *Set, selection: ?*ResourceSelection, which: Which) !void {
    const document = set.liveDocument() orelse return;
    if (set.retired or set.members.items.len == 0) return;
    const hold = engine.holdTeardowns(set.realm);
    defer hold.release();
    // (A font that is at hand moves lines and the lengths that are made of it, and none does before every text was looked at.)
    set.holdNews();
    defer set.tellNews();
    var selector: UsedFonts = .{ .set = set, .described = try set.takeDescribed(), .auditing = which.auditing, .room = .init(set.allocator), .document = document };
    defer selector.deinit();
    defer set.giveDescribed(selector.described);
    if (!selector.described.hasUnasked()) {
        // Nothing that the page shows asks for one, until another face comes or one could not be had (`Set.othersMayBeNeeded`).
        if (!which.auditing) if (hooks.engineOf(document)) |style| if (style.resourceState()) |resources| {
            resources.font_interested = false;
        };
        return;
    }
    if (!which.auditing) {
        for (set.figures_wanted.items) |one| if (selector.familyOf(one.family)) |family| {
            const chosen = try selector.chosenOf(try selector.room.allocator().dupe(UsedFonts.Known, &.{.{ .family = family }}), one.request);
            if (!chosen.all_asked) try selector.selectLetter(chosen, ' ', .line);
        };
        set.forgetWanted();
    }
    if (which.touched) |touched| {
        for (touched) |*one| if (one.nodeIn(document)) |node| try selector.selectTouched(selection, node, one.below);
        return keepLineEnds(&selector, selection);
    }
    const root = @import("../instance_bridge.zig").getNodeBase(document) orelse return;
    if (!which.auditing) {
        set.named.forget(set.allocator);
        set.named.whole = true;
    }
    errdefer if (!which.auditing) set.named.forget(set.allocator);
    var walk: ShadowIncludingWalk = .init(root);
    while (walk.next()) |node| {
        // No text is shown in what is not shown itself, and no style is made there for the asking (resource_loading.selectResourcesIn).
        if (node.node_type == NodeBase.ELEMENT_NODE and !try @import("engine.zig").showsTexts(selection, node)) {
            walk.passOver(node);
            continue;
        }
        try selector.selectNode(selection, node);
    }
    return keepLineEnds(&selector, selection);
}

/// What stands where the lines of `node`, an element or a text, end, in its own font: each is asked for where the layout says that it is there.
const LineTexts = struct {
    held: @import("engine.zig").HeldStyle,
    cut: []const u8 = "",
    last: []const u8 = "",
    hyphen: []const u8 = "",

    /// Null where it is not shown. The texts are `selector`'s.
    fn of(selector: *UsedFonts, selection: ?*ResourceSelection, instance: *runtime.Instance) !?LineTexts {
        const node = @import("../instance_bridge.zig").getNodeBase(instance) orelse return null;
        const engine_mod = @import("engine.zig");
        // held-style: it goes with the answer, whose caller releases it
        const held = (if (node.isText()) try engine_mod.fontStyleForText(selection, node) else try engine_mod.fontStyleForControl(selection, instance)) orelse return null;
        errdefer held.release();
        const room = selector.room.allocator();
        var out: LineTexts = .{ .held = held };
        const endOf = @import("../box_paint.zig").endOf;
        if (node.isText()) {
            const hyphen = held.style.get(.hyphenate_character);
            if (hyphen == .text) out.hyphen = try endOf(room, hyphen, true);
            return out;
        }
        const is_turned = held.style.keyword(.direction) == .rtl;
        out.cut = try endOf(room, held.style.get(.text_overflow), is_turned);
        out.last = try endOf(room, held.style.get(.block_ellipsis), is_turned);
        return out;
    }

    fn need(self: *const LineTexts, selector: *UsedFonts) !bool {
        for ([_][]const u8{ self.cut, self.last, self.hyphen }) |text| if (try selector.wouldAsk(self.held.style, text)) return true;
        return false;
    }
};

/// Of the elements and texts that `selector` came by, those are kept whose lines may end with a letter for which nobody has asked for the font: `selectLineEnds` asks the layout of them, and of no
/// other. Most pages have none: the "…" is in the font of their texts.
fn keepLineEnds(selector: *UsedFonts, selection: ?*ResourceSelection) !void {
    if (selector.ends.items.len == 0) return;
    const document = selector.document.?;
    if (!hooks.layoutOf(document, .is_made)) return;
    const resources = (hooks.engineOf(document) orelse return).resourceState() orelse return;
    for (selector.ends.items) |instance| {
        const texts = try LineTexts.of(selector, selection, instance) orelse continue;
        defer texts.held.release();
        if (try texts.need(selector)) try resources.keepLineEnds(instance);
    }
}

/// CSS Fonts 4 4.1: "a user agent can selectively download only those faces that are needed for a given piece of text". The strings of `text-overflow`, `block-ellipsis` and `hyphenate-character` are
/// shown where a line has no room, which the layout alone knows (GitHub #2370). Of the ones that wait for a face (`keepLineEnds`), those that are shown have it asked for, like any text; the others wait
/// for another layout. Chrome 160, Firefox 162 and Safari 27.3 have it so for the first two. For the last one, Firefox and Safari ask at each place where a word could be divided.
pub fn selectLineEnds(set: *Set, selection: ?*ResourceSelection, resources: *@import("resource_loading.zig").State) !void {
    const document = set.liveDocument() orelse return;
    if (set.retired) return;
    const hold = engine.holdTeardowns(set.realm);
    defer hold.release();
    const waiting = &resources.line_ends;
    const isStill = struct {
        fn isStill(instance: *runtime.Instance, generation: u64) bool {
            return runtime.SlabAllocator.generationOf(instance) == generation;
        }
    }.isStill;
    // (The layout reads the fonts too: it is asked before they are taken in hand.)
    const shown = try set.allocator.alloc(platform.LineEnds, waiting.count());
    defer set.allocator.free(shown);
    for (waiting.keys(), waiting.values(), shown) |instance, generation, *its| its.* = if (isStill(instance, generation)) hooks.lineEnds(instance) else .{};
    resources.lines_asked = hooks.layoutNumber(document);
    set.holdNews();
    defer set.tellNews();
    var selector: UsedFonts = .{ .set = set, .described = try set.takeDescribed(), .room = .init(set.allocator), .document = document };
    defer selector.deinit();
    defer set.giveDescribed(selector.described);
    // From the last one on: one that goes has the last in its place.
    var at = shown.len;
    while (at != 0) {
        at -= 1;
        const instance = waiting.keys()[at];
        const texts = (if (isStill(instance, waiting.values()[at])) try LineTexts.of(&selector, selection, instance) else null) orelse {
            waiting.swapRemoveAt(at);
            continue;
        };
        defer texts.held.release();
        const its = shown[at];
        if (its.cut) try selector.selectShown(texts.held.style, texts.cut);
        if (its.last) try selector.selectShown(texts.held.style, texts.last);
        if (its.hyphen) try selector.selectShown(texts.held.style, texts.hyphen);
        if (!try texts.need(&selector)) waiting.swapRemoveAt(at);
    }
}

/// The faces that `text` in `style` needs, where it is in no node: a canvas's text asks for them when it is measured or drawn (HTML 4.12.5.1.4: a font that is not
/// loaded yet is "treated as if it was an unknown font", so this text has another one). As cheap as nothing once all faces were asked for.
pub fn selectForText(set: *Set, style: *const css.computed_style.ComputedStyle, text: []const u8) !void {
    if (set.retired or set.members.items.len == 0) return;
    const described = try set.takeDescribed();
    defer set.giveDescribed(described);
    if (!described.hasUnasked()) return;
    const hold = engine.holdTeardowns(set.realm);
    defer hold.release();
    var selector: UsedFonts = .{ .set = set, .described = described, .auditing = false, .room = .init(set.allocator) };
    defer selector.deinit();
    try selector.selectText(style, text);
}

/// Q63: value writes change rendered glyphs without a DOM mutation. The
/// common no-font-interest path is O(1), allocates nothing and never fetches.
pub fn controlValueChanged(element: *runtime.Instance, has_style_state: bool) void {
    @import("../layout_source.zig").shownTextChanged(element);
    // A control's first selection is already pending through insertion or
    // style changes. Its owner remembers the first ElementStyle creation;
    // that state survives cache drops. The false path needs no lookup.
    if (!has_style_state) return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    const style = hooks.engineOf(document) orelse return;
    const resources = style.resourceState() orelse return;
    if (!resources.readsControls()) return;
    // The bridge lookup takes a mutex. An uninterested document needs no
    // connectedness query; keep that lookup on the active-font path only.
    const node = @import("../instance_bridge.zig").getNodeBase(element) orelse return;
    if (!node.is_connected) return;
    resources.touch(element, false);
    resources.invalidate();
}

/// Q48: Blink and Gecko update font selection when a previously settled
/// ready promise is read after invalidation. Never select images or settle
/// ready here; those actions belong to the rendering opportunity.
pub fn flushSettledReady(set: *Set) !void {
    if (set.retired) return;
    const document = set.liveDocument() orelse {
        // A worker's set, asked for the first time: it is as far as its faces are (`facesChanged`).
        if (set.environment_pending and !set.realm.isWindow()) set.environmentReady();
        return;
    };
    if (!set.ready.fulfilled) return;
    const style = hooks.engineOf(document) orelse return;
    const resources = style.resourceState() orelse return;
    if (!resources.pending or !document_activity.fullyActive(document, resources.document_generation)) return;
    try selectUsedFonts(set, null, .{});
}

const InstanceLink = struct {
    instance: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,

    fn to(instance: *runtime.Instance) InstanceLink {
        return .{ .instance = instance, .generation = runtime.SlabAllocator.generationOf(instance), .realm = instance.ctx };
    }
    fn isLive(self: InstanceLink) bool {
        return self.realm.hasEngine() and runtime.SlabAllocator.generationOf(self.instance) == self.generation;
    }
};

/// Font Loading 3 §3's ordered set and status lists. A member is traced from
/// this set; its reverse notification link is generation-checked and weak.
/// The generic WebIDL interface-valued setlike adapter is a separate owner.
pub const Set = struct {
    owner: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,
    allocator: Allocator,
    /// Document owns this set. This is a non-owning back link (Q4).
    document: ?InstanceLink,
    ready: OwnerPromise = .{ .slot = .{ .name = "FontFaceSet:ready" } },
    members: std.ArrayList(Member) = .empty,
    pending_loads: std.ArrayList(*SetLoad) = .empty,
    status: enum { loading, loaded } = .loaded,
    next_id: u64 = 0,
    retired: bool = false,
    environment_pending: bool = true,
    /// What the members say of themselves, once something asked, for as long as `forgetDescribed` is not called. Whoever uses it
    /// takes it out (`takeDescribed`), so that no change can free it under them.
    described: ?*Described = null,
    faces_version: u64 = 0,
    /// What the layout got for its styles, and the version of the fonts by which it was made (`fontsMoved`).
    layout_fonts: @import("layout_fonts.zig").Known = .{},
    fonts_version: u64 = 0,
    /// The fonts' own rules for languages, as of `version` of the fonts: whether there are any, and the tag of the last language that was asked for, one that some font knows, or 0.
    languages: struct { version: ?u64 = null, any: bool = false, last: [16]u8 = undefined, last_len: u8 = 0xFF, tag: u32 = 0 } = .{},
    /// How many hold back what the layout is told of the faces that come and go (`holdNews`), and what it is to be told since.
    news_held: u32 = 0,
    news: News = .{},
    named: NamedFamilies = .{},
    /// The families that a length was made of the figures of, before anything asked for their fonts (`figuresOf`): the next selection does, as for a text of a space.
    figures_wanted: std.ArrayList(struct { family: []u8, request: MatchRequest }) = .empty,
    /// The active sheets that the CSS-connected members were made from (engine.fontRulesVersion), once `reconcile` has gone over
    /// all of their rules.
    reconciled: ?u64 = null,
    /// The set entries as the binding's setlike members read them
    /// (`setlikeView`).
    entries_view: @import("webidl").setlike.PlatformObjects = undefined,

    pub const Member = struct {
        face: InstanceLink,
        id: u64,
        state: enum { idle, loading, loaded, failed } = .idle,
        css_connected: bool = false,
    };

    pub fn init(owner: *runtime.Instance, document: ?*runtime.Instance) Set {
        return .{ .owner = owner, .generation = runtime.SlabAllocator.generationOf(owner), .realm = owner.ctx, .allocator = owner.ctx.allocator, .document = if (document) |doc| InstanceLink.to(doc) else null };
    }
    /// Whether a font of the set has rules of their own for some language: else nobody has to know what a text is in.
    pub fn knowsLanguages(self: *Set) bool {
        const known = &self.languages;
        if (known.version != self.fonts_version) known.* = .{ .version = self.fonts_version, .any = for (self.members.items) |*member| {
            const font = fontOf(member) orelse continue;
            if (font.letters) |letters| if (letters.languages.len != 0) break true;
        } else false };
        return known.any;
    }

    /// The tag by which a font of the set knows the language of a text in `style`; 0: none does.
    pub fn languageTag(self: *Set, style: *const css.computed_style.ComputedStyle, language: []const u8) u32 {
        if (!self.knowsLanguages()) return 0;
        if (font_languages.overrideOf(style)) |tag| return if (self.knows(tag)) tag else 0;
        const known = &self.languages;
        if (known.last_len == language.len and std.mem.eql(u8, known.last[0..known.last_len], language)) return known.tag;
        const tag = for (font_languages.tagsOf(language)) |tag| {
            if (tag != 0 and self.knows(tag)) break tag;
        } else 0;
        if (language.len <= known.last.len) {
            @memcpy(known.last[0..language.len], language);
            known.last_len = @intCast(language.len);
            known.tag = tag;
        }
        return tag;
    }

    fn fontOf(member: *const Member) ?*const LoadedFont {
        if (!member.face.isLive()) return null;
        return (hooks.fontFaceOf(member.face.instance) orelse return null).font;
    }

    fn knows(self: *const Set, language: u32) bool {
        return for (self.members.items) |*member| {
            if (fontOf(member)) |font| if (font.knows(language)) break true;
        } else false;
    }

    pub fn ownerLive(self: *const Set) bool {
        return self.realm.hasEngine() and runtime.SlabAllocator.generationOf(self.owner) == self.generation;
    }

    /// Whether a face of the set holds the document's load event back
    /// (`resource_loading.holdsLoad`).
    pub fn holdsLoad(self: *const Set) bool {
        for (self.members.items) |member| if (member.state == .loading and member.face.isLive()) {
            const face = hooks.fontFaceOf(member.face.instance) orelse continue;
            if (face.load) |under_way| if (under_way.delaying_load_event) return true;
        };
        return false;
    }

    /// Whether some text may have letters that nobody sees yet (`Face.isWaitedFor`).
    pub fn isWaitedFor(self: *const Set) bool {
        if (self.status != .loading) return false;
        for (self.members.items) |member| if (member.state == .loading and member.face.isLive()) {
            if ((hooks.fontFaceOf(member.face.instance) orelse continue).isWaitedFor()) return true;
        };
        return false;
    }

    pub fn takeDescribed(self: *Set) Allocator.Error!*Described {
        if (self.described) |kept| if (!kept.stands()) self.forgetDescribed();
        const kept = self.described orelse return Described.of(self, true);
        self.described = null;
        errdefer kept.destroy(self.allocator);
        if (audits) try kept.audit(self);
        return kept;
    }

    /// Its user is done with `described`: it is kept if it still says what is so.
    pub fn giveDescribed(self: *Set, described: *Described) void {
        if (described.version != self.faces_version or self.described != null) return described.destroy(self.allocator);
        self.described = described;
    }

    /// A face came, went, took another place, or says something else of itself.
    fn forgetDescribed(self: *Set) void {
        self.faces_version += 1;
        const kept = self.described orelse return;
        self.described = null;
        kept.destroy(self.allocator);
    }

    /// What the face of the family `name` that is there and is asked first (its last rule's, CSS Fonts 4 5.2) says of itself, for `request`, and how high its lines are; `absent` where no face of that name is
    /// loaded that has `letter`, a space (CSS Fonts 4 5.1, "first available font") or a "0", and `undeclared` where there is none at all. `zero`: how wide the "0" is that was
    /// asked for, in ems, where that is not as the font says of itself, and whether it goes by the font size (`layout_fonts.zeroOf`).
    pub fn figuresOf(self: *Set, name: []const u8, request: MatchRequest, view: css.font_request.View, letter: enum { space, zero }) Allocator.Error!union(enum) {
        font: struct { metrics: platform.FontMetrics, line: layout_fonts.Line, zero: ?f64, by_size: bool },
        absent,
        undeclared,
    } {
        if (self.members.items.len == 0) return .undeclared;
        const described = try self.takeDescribed();
        defer self.giveDescribed(described);
        const at = Described.indexIn(described.families, name) orelse return .undeclared;
        const places = described.choose(&described.families[at], request);
        var left = places.len;
        while (left > 0) {
            left -= 1;
            const place = places[left];
            if (!textIntersects(described.faces[place].ranges, if (letter == .space) " " else "0")) continue;
            const face = described.faceAt(place) orelse continue;
            const font = face.font orelse {
                // "The first available font ... is used for font-relative units" (CSS Fonts 4 5.1), in a box without a text too: 10ex of a rule's font has it loaded,
                // in Chrome (FontFallbackList::PrimarySimpleFontData), in Firefox (gfxFontGroup::GetFirstValidFont) and in Safari (FontCascadeFonts::primaryFont).
                if (face.status == .unloaded and !face.binary and letter == .space) try self.wantFigures(name, request);
                continue;
            };
            const zero = if (letter == .zero) try layout_fonts.zeroOf(self.allocator, face, font, &described.faces[place].matching, view) else null;
            return .{ .font = .{ .metrics = font.metrics, .line = .of(face, &font.metrics), .zero = if (zero) |its| its.ems else null, .by_size = if (zero) |its| its.by_size else false } };
        }
        return .absent;
    }

    fn wantFigures(self: *Set, name: []const u8, request: MatchRequest) Allocator.Error!void {
        for (self.figures_wanted.items) |one| if (std.meta.eql(one.request, request) and std.mem.eql(u8, one.family, name)) return;
        const document = self.liveDocument() orelse return;
        try self.figures_wanted.ensureUnusedCapacity(self.allocator, 1);
        self.figures_wanted.appendAssumeCapacity(.{ .family = try self.allocator.dupe(u8, name), .request = request });
        if (hooks.engineOf(document)) |style| {
            // (Before a script is told of a length: `scriptStyle`.)
            if (style.rare) |rare| rare.figures_wanted = true;
            if (style.resourceState()) |resources| resources.ask();
        }
    }

    fn forgetWanted(self: *Set) void {
        for (self.figures_wanted.items) |one| self.allocator.free(one.family);
        self.figures_wanted.clearRetainingCapacity();
    }

    /// `face`, a member of the family `name`, came (`more` is 1), goes (-1), has loaded its font, could not, or says something else of itself: the layout measures the
    /// texts again that have other fonts for it (layout_fonts.zig), and what lengths were made of a font's figures are others (font_figures.zig).
    fn fontsMoved(self: *Set, face: *const Face, name: []const u8, more: i2) void {
        if (self.retired) return;
        self.holdNews();
        defer self.tellNews();
        self.news.add(self.allocator, name, more, face.font != null) catch {
            self.news.of_all = true;
        };
    }

    /// The faces that come and go from here to `tellNews`, one behind the other, are told to the layout together: a sheet's, all of them. (Spotify's start page has
    /// 172 rules of 27 families. WebKit's CSSFontSelector::fontModified says nothing while buildStarted's build is underway; Blink's StyleEngine::MarkFontsNeedUpdate
    /// waits for the next update of the styles.)
    fn holdNews(self: *Set) void {
        self.news_held += 1;
    }

    const News = struct {
        /// By what their faces say as their font-family. `more`: how many came beyond those that went. `now`: how many there are, where that is asked for.
        families: std.StringArrayHashMapUnmanaged(struct { more: i32 = 0, has_font: bool = false, now: u32 = 0 }) = .empty,
        /// There was no memory for a name.
        of_all: bool = false,

        fn add(self: *News, allocator: Allocator, name: []const u8, more: i2, has_font: bool) Allocator.Error!void {
            const entry = try self.families.getOrPut(allocator, name);
            if (!entry.found_existing) {
                errdefer _ = self.families.pop();
                entry.key_ptr.* = try allocator.dupe(u8, name);
                entry.value_ptr.* = .{};
            }
            entry.value_ptr.more += more;
            entry.value_ptr.has_font = entry.value_ptr.has_font or has_font;
        }

        fn deinit(self: *News, allocator: Allocator) void {
            for (self.families.keys()) |name| allocator.free(name);
            self.families.deinit(allocator);
            self.* = .{};
        }
    };

    fn tellNews(self: *Set) void {
        self.news_held -= 1;
        if (self.news_held != 0 or self.news.families.count() == 0 and !self.news.of_all) return;
        defer self.news.deinit(self.allocator);
        if (self.retired) return;
        const document = self.liveDocument() orelse return;
        const figures = @import("font_figures.zig");
        const is_laid_out = @import("../refcount.zig").layoutWatched(document);
        // Most sheets come before the first layout, which gets what is there then.
        if (!is_laid_out and !figures.areKept(document)) {
            self.fonts_version += 1;
            return;
        }
        var room: std.heap.ArenaAllocator = .init(self.allocator);
        defer room.deinit();
        const names: ?[]const []const u8 = if (self.news.of_all) null else self.movedNames(document, room.allocator()) catch null;
        if (names) |its| if (its.len == 0) {
            // A length may be made of the figures of a face that came without its font, which nobody asked for yet (`wantFigures`).
            for (self.news.families.values()) |family| if (family.more > 0) return figures.moved(document);
            return;
        };
        self.fonts_version += 1;
        figures.moved(document);
        if (is_laid_out) _ = @import("layout_fonts.zig").moved(self, @import("../instance_bridge.zig").getNodeBase(document) orelse return, names);
    }

    /// The families of `news` for which a text may have other fonts. Where one of them has a font, a face without one says something too: a text of its weight has it
    /// instead of the one that is there. Where none has, there is the name alone, which hides an installed font of that name, or no more.
    fn movedNames(self: *Set, document: *runtime.Instance, room: Allocator) Allocator.Error![]const []const u8 {
        const families = &self.news.families;
        const all_have = for (families.values()) |family| {
            if (!family.has_font) break false;
        } else true;
        if (!all_have) for (self.members.items) |member| {
            const face = (if (member.face.isLive()) hooks.fontFaceOf(member.face.instance) else null) orelse continue;
            const family = families.getPtr(face.getDescriptor("font-family")) orelse continue;
            family.now += 1;
            family.has_font = family.has_font or face.font != null;
        };
        var names: std.ArrayList([]const u8) = .empty;
        for (families.keys(), families.values()) |descriptor, family| {
            const had = @as(i64, family.now) != family.more;
            if (!family.has_font and had == (family.now != 0)) continue;
            // A name that is no list of words is written as a string: "Source Sans 3".
            var stream = Stream.init(descriptor);
            const name = (try readFamily(room, &stream) orelse continue).name;
            if (family.has_font or hooks.knowsFamily(document, name)) try names.append(room, name);
        }
        return names.items;
    }

    /// The members whose family, axes and ranges the shorthand `font` and `text` ask for, in the order of `matchFontForText`;
    /// null for a `font` that is none. The caller frees them.
    fn membersFor(self: *Set, font: []const u8, text: []const u8) Allocator.Error!?[]InstanceLink {
        var options: css.font_request.Options = .{ .allocator = self.allocator };
        if (self.liveDocument()) |document| {
            const media = hooks.mediaValues(document);
            options.viewport_width = media.width;
            options.viewport_height = media.height;
        }
        const described = try self.takeDescribed();
        defer self.giveDescribed(described);
        const matched = try matchFontForText(options, described.faces, font, text) orelse return null;
        defer self.allocator.free(matched.indices);
        const links = try self.allocator.alloc(InstanceLink, matched.indices.len);
        for (links, matched.indices) |*link, place| link.* = described.links[place];
        return links;
    }

    /// Loading3 §3.2 steps 1–4. Q24 follows the three engines' synchronous
    /// initiation and empty result; face completion still uses its own tasks.
    pub fn load(self: *Set, font: []const u8, text: []const u8) !engine.Owned {
        if (self.retired or !self.ownerLive()) return error.InvalidStateError;
        const allocator = self.allocator;
        const realm = self.realm;
        // WebIDL's current realm creates operation results; the Set's
        // relevant realm still owns all activity and retention (Q45).
        const result_realm = engine.currentRealm() orelse realm;
        if (!result_realm.hasEngine()) return error.InvalidStateError;
        var capability: ?engine.PromiseCapability = try engine.createPromise(result_realm);
        defer if (capability) |*pending| engine.releasePromiseCapability(pending);
        const result = try engine.retainValue(result_realm, capability.?.promiseValue().?);
        errdefer result.release();
        const matched = try self.membersFor(font, text) orelse {
            // Step 3: syntax rejects the promise with a DOMException.
            if (!result_realm.hasEngine()) return result;
            const exception = try engine.createDOMException(result_realm, "SyntaxError", "Invalid font shorthand.");
            defer exception.release();
            if (result_realm.hasEngine()) try engine.rejectPromise(&capability.?, exception.borrow());
            return result;
        };
        defer allocator.free(matched);
        if (matched.len == 0) {
            if (!result_realm.hasEngine()) return result;
            const empty = try engine.createSequenceOfValues(result_realm, &.{});
            defer empty.release();
            if (result_realm.hasEngine()) try engine.resolvePromise(&capability.?, empty.borrow());
            return result;
        }
        // Q44: a void pending keep can fail before wrapping. An owned wrapper
        // makes the counted keep below infallible and protects the setup call.
        const owner_root = try engine.retainValue(realm, .{ .instance = self.owner });
        defer owner_root.release();
        const pending = try SetLoad.create(self, result_realm, capability.?, matched);
        capability = null; // The record owns it after successful creation.
        defer pending.release(); // Setup hold, independent of list/reactions.
        errdefer pending.cancel();
        try self.pending_loads.append(allocator, pending);
        pending.retain();
        pending.attached = true;
        try engine.keepPlatformObjectAliveChecked(self.owner);
        pending.kept = true;
        try pending.start();
        return result;
    }

    /// Font Loading 3 §3.3 check(font, text), steps 2-3: "find the matching
    /// font faces" (§3.1, as load() does; Crane's faces are the set's own -
    /// it has no system font that could load), "If a syntax error was
    /// returned, throw a SyntaxError"; "If font face list is empty, or all
    /// fonts in the font face list either have a status attribute of
    /// "loaded" or are system fonts, return true. Otherwise, return false."
    /// Starts no load.
    pub fn check(self: *Set, font: []const u8, text: []const u8) !bool {
        if (self.retired or !self.ownerLive()) return error.InvalidStateError;
        const matched = try self.membersFor(font, text) orelse return error.SyntaxError;
        defer self.allocator.free(matched);
        for (matched) |link| {
            if (!link.isLive()) continue;
            const face = hooks.fontFaceOf(link.instance) orelse continue;
            if (face.status != .loaded) return false;
        }
        return true;
    }

    fn detachPendingLoad(self: *Set, pending: *SetLoad) void {
        for (self.pending_loads.items, 0..) |candidate, index| if (candidate == pending) {
            _ = self.pending_loads.orderedRemove(index);
            pending.attached = false;
            pending.release(); // The set's one record reference.
            return;
        };
        unreachable; // An attached live record belongs to this list.
    }

    fn cancelPendingLoads(self: *Set) void {
        while (self.pending_loads.pop()) |pending| {
            // Removal also works when realm teardown has invalidated the
            // owner link; cancel then needs no lookup back into the set.
            pending.attached = false;
            pending.cancel();
            pending.release();
        }
    }

    /// Font Loading 3 §3: the set entries for WebIDL's setlike members
    /// (3.7.12: size, has, forEach, keys, values, entries and the iterator;
    /// add, delete and clear are the interface's own). Each read reconciles
    /// the CSS-connected faces first, as every other member does (the
    /// impl's setOf), so the "iteration order" is §3's: the CSS-connected
    /// faces in document order of their rules, then the others in insertion
    /// order (`members`, as reconcile keeps it). An iterator is a position
    /// (webidl.setlike.PlatformObjects: Gecko and WebKit keep an index).
    pub fn setlikeView(self: *Set) *@import("webidl").setlike.PlatformObjects {
        self.entries_view = .{ .context = self, .vtable = &entries_vtable };
        return &self.entries_view;
    }
    const entries_vtable: @import("webidl").setlike.PlatformObjects.VTable = .{ .size = entriesSize, .contains = entriesContain, .after = entriesAfter };
    fn entriesOf(context: *anyopaque) *Set {
        const self: *Set = @ptrCast(@alignCast(context));
        // A reconcile that cannot allocate leaves the entries as they were.
        self.reconcile() catch {};
        return self;
    }
    fn entriesSize(context: *anyopaque) usize {
        const self = entriesOf(context);
        var count: usize = 0;
        for (self.members.items) |member| count += @intFromBool(member.face.isLive());
        return count;
    }
    fn entriesContain(context: *anyopaque, value: *anyopaque) bool {
        const self = entriesOf(context);
        return self.indexOf(@ptrCast(@alignCast(value))) != null;
    }
    fn entriesAfter(context: *anyopaque, sequence: u64) ?@import("webidl").setlike.PlatformObjects.Entry {
        const self = entriesOf(context);
        var index: usize = @intCast(sequence);
        while (index < self.members.items.len) : (index += 1) {
            const member = self.members.items[index];
            if (!member.face.isLive()) continue;
            return .{ .sequence = index + 1, .value = member.face.instance };
        }
        return null;
    }

    pub fn liveDocument(self: *const Set) ?*runtime.Instance {
        const link = self.document orelse return null;
        return if (link.isLive()) link.instance else null;
    }
    pub fn deinit(self: *Set) void {
        const hold = engine.holdTeardowns(if (self.ownerLive()) self.realm else null);
        defer hold.release();
        self.retired = true;
        self.cancelPendingLoads();
        self.pending_loads.deinit(self.allocator);
        for (self.members.items) |member| self.endMember(member);
        self.forgetDescribed();
        self.layout_fonts.deinit(self.allocator);
        self.news.deinit(self.allocator);
        self.named.deinit(self.allocator);
        self.forgetWanted();
        self.figures_wanted.deinit(self.allocator);
        self.members.deinit(self.allocator);
        self.ready.deinit(self.owner, self.ownerLive());
    }
    pub fn discard(self: *Set) void {
        const hold = engine.holdTeardowns(if (self.ownerLive()) self.realm else null);
        defer hold.release();
        self.retired = true;
        self.cancelPendingLoads();
        if (self.ownerLive()) self.ready.abandon(self.owner);
    }
    fn indexOf(self: *const Set, face: *runtime.Instance) ?usize {
        for (self.members.items, 0..) |member, index| if (member.face.instance == face and member.face.isLive()) return index;
        return null;
    }
    fn memberSlot(id: u64, buffer: *[64]u8) engine.TracedSlot {
        return .{ .name = std.fmt.bufPrint(buffer, "FontFaceSet:member:{d}", .{id}) catch unreachable };
    }
    pub fn add(self: *Set, instance: *runtime.Instance) !void {
        if (self.indexOf(instance) != null) return;
        const face = hooks.fontFaceOf(instance) orelse return error.InvalidStateError;
        // Font Loading 3 §3 add steps 1–2: existing entries are a no-op;
        // a CSS-connected face cannot be added to a different font source.
        if (face.css_rule != null) return error.InvalidModificationError;
        try self.addMember(face, false);
    }
    fn addMember(self: *Set, face: *Face, css_connected: bool) !void {
        const instance = face.owner;
        try self.members.ensureUnusedCapacity(self.allocator, 1);
        try face.memberships.ensureUnusedCapacity(face.allocator, 1);
        const id = self.next_id;
        // Kept, then listed (lane traceerr1): a failed edge adds no member.
        var slot_buffer: [64]u8 = undefined;
        try engine.traceChildChecked(self.owner, instance, memberSlot(id, &slot_buffer));
        self.next_id += 1;
        self.members.appendAssumeCapacity(.{ .face = InstanceLink.to(instance), .id = id, .css_connected = css_connected });
        face.memberships.appendAssumeCapacity(InstanceLink.to(self.owner));
        self.forgetDescribed();
        if (face.status == .loading) self.faceStatusChanged(face);
        // (One that was asked for by a text, or that a script had the bytes of, no text asks for.)
        if (face.isNewToTexts()) self.othersMayBeNeeded(face);
        self.facesChanged();
        self.fontsMoved(face, face.getDescriptor("font-family"), 1);
    }
    fn endMember(self: *Set, member: Member) void {
        self.forgetDescribed();
        self.othersMayBeNeeded(if (member.face.isLive()) hooks.fontFaceOf(member.face.instance) else null);
        if (member.face.isLive()) if (hooks.fontFaceOf(member.face.instance)) |face| {
            for (face.memberships.items, 0..) |link, index| if (link.instance == self.owner and link.generation == self.generation) {
                _ = face.memberships.orderedRemove(index);
                break;
            };
            self.fontsMoved(face, face.getDescriptor("font-family"), -1);
        };
        if (self.ownerLive()) {
            var slot_buffer: [64]u8 = undefined;
            engine.forgetTracedChild(self.owner, memberSlot(member.id, &slot_buffer));
        }
    }
    pub fn remove(self: *Set, face: *runtime.Instance) bool {
        const index = self.indexOf(face) orelse return false;
        if (self.members.items[index].css_connected) return false;
        const member = self.members.orderedRemove(index);
        self.endMember(member);
        self.facesChanged();
        return true;
    }
    fn removeCss(self: *Set, face: *runtime.Instance) bool {
        const index = self.indexOf(face) orelse return false;
        if (!self.members.items[index].css_connected) return false;
        const member = self.members.orderedRemove(index);
        self.endMember(member);
        self.environmentChanged();
        return true;
    }
    pub fn clear(self: *Set) void {
        self.holdNews();
        defer self.tellNews();
        var index: usize = self.members.items.len;
        while (index > 0) {
            index -= 1;
            if (self.members.items[index].css_connected) continue;
            self.endMember(self.members.orderedRemove(index));
        }
        self.facesChanged();
    }

    /// Font Loading 3 §§2.3/4.2: reconcile native CSS entries without
    /// loading any font. Gecko's FontFaceSetDocumentImpl::UpdateRules
    /// retains surviving identities, orders CSS entries first, and removes
    /// duplicates before appending non-rule faces. Take that design only.
    pub fn reconcile(self: *Set) !void {
        if (self.retired) return;
        const document = self.liveDocument() orelse return;
        // Every frame that looks for fonts asks. The rules are the ones that were gone over for as long as the build of the sheets
        // is: a rule that comes, goes or is edited, and a media query that answers otherwise, make another.
        const rules = try @import("engine.zig").fontRulesVersion(document);
        if (self.reconciled == rules) return if (audits) self.auditRules(document);
        self.reconciled = null;
        var gather: RuleGathering = .{ .allocator = self.allocator, .document = document };
        defer gather.deinit();
        // The active-rule visitor lends its compiled pointers and forbids
        // mutation. Finish the whole borrowed walk before changing faces.
        try @import("engine.zig").visitFontRules(document, &gather);

        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        self.holdNews();
        defer self.tellNews();
        var index: usize = 0;
        while (index < self.members.items.len) {
            const member = self.members.items[index];
            if (!member.css_connected) {
                index += 1;
                continue;
            }
            const face = if (member.face.isLive()) hooks.fontFaceOf(member.face.instance) else null;
            const present = if (face) |f| blk: {
                const rule = f.css_rule orelse break :blk false;
                for (gather.rules.items) |desired| if (desired == rule) break :blk true;
                break :blk false;
            } else false;
            if (present) {
                index += 1;
                continue;
            }
            if (face) |f| {
                f.disconnect();
            } else {
                self.endMember(self.members.orderedRemove(index));
            }
        }

        for (gather.rules.items, 0..) |rule, position| {
            const existing = for (self.members.items, 0..) |member, i| {
                if (!member.css_connected or !member.face.isLive()) continue;
                const face = hooks.fontFaceOf(member.face.instance) orelse continue;
                if (face.css_rule == rule) break i;
            } else null;
            const found = if (existing) |i| i else blk: {
                const instance = try interfaces.FontFace.init(self.allocator, self.realm);
                const generation = runtime.SlabAllocator.generationOf(instance);
                defer instance.releaseIfUnwrapped(generation);
                const face = hooks.fontFaceOf(instance) orelse return error.InvalidStateError;
                try face.connect(rule);
                try self.addMember(face, true);
                break :blk self.members.items.len - 1;
            };
            if (found != position) {
                const member = self.members.items[found];
                std.mem.copyBackwards(Member, self.members.items[position + 1 .. found + 1], self.members.items[position..found]);
                self.members.items[position] = member;
                self.forgetDescribed();
                // Of two that say the same of themselves the later one goes first. (One that has just come is told of already.)
                if (existing != null) if (hooks.fontFaceOf(member.face.instance)) |face| self.fontsMoved(face, face.getDescriptor("font-family"), 0);
            }
        }
        self.reconciled = rules;
    }

    /// The fonts that the document's rules bring with them, at an address that is their data, are there at once, and no other is asked for: a drawing that is a picture loads nothing (SVG 2, "secure
    /// static mode"), and nobody waits for it. (A font that has more than one source has the first of these that is one.)
    pub fn takeBrought(self: *Set) !void {
        if (platform.capabilities.font_decoding == .unsupported) return;
        try self.reconcile();
        const hold = engine.holdTeardowns(self.realm);
        defer hold.release();
        for (self.members.items) |member| {
            if (!member.face.isLive()) continue;
            const face = hooks.fontFaceOf(member.face.instance) orelse continue;
            if (face.status != .unloaded or face.retired) continue;
            var sources = (try parseSources(self.allocator, face.getDescriptor("src"))) orelse continue;
            defer sources.deinit();
            for (sources.items) |*source| {
                const address = std.mem.trim(u8, source.value, " \t\n\r\x0C");
                if (source.kind != .url or !std.ascii.startsWithIgnoreCase(address, "data:")) continue;
                var read = (fetch.algorithms.processDataUrl(self.allocator, address) catch continue) orelse continue;
                defer read.deinit();
                var font: ?*LoadedFont = null;
                defer if (font) |its| its.release();
                if (try readFontData(self.allocator, read.body, "", &font) != .valid) continue;
                try face.succeed(font);
                break;
            }
        }
    }

    /// The @font-face rules that a document's own sheets have, each once and held, in the order of the sheets.
    const RuleGathering = struct {
        allocator: Allocator,
        document: *runtime.Instance,
        rules: std.ArrayList(*Rule) = .empty,

        pub fn visit(gather: *RuleGathering, rule: *Rule, root: *runtime.Instance) !void {
            // Q37: document scope only until typed tree-scoped font
            // references arrive from row119. Never leak a shadow face.
            if (root != gather.document or rule.data != .font_face) return;
            const font = &rule.data.font_face;
            if (font.sources == null or descriptorValue(&font.block, "font-family").len == 0) return;
            for (gather.rules.items) |existing| if (existing == rule) return;
            try gather.rules.append(gather.allocator, rule);
            rule.ref();
        }
        fn deinit(gather: *RuleGathering) void {
            for (gather.rules.items) |rule| rule.unref();
            gather.rules.deinit(gather.allocator);
        }
    };

    /// Debug: the CSS-connected members are those of the rules that a walk finds now, in their order.
    fn auditRules(self: *Set, document: *runtime.Instance) !void {
        var gather: RuleGathering = .{ .allocator = self.allocator, .document = document };
        defer gather.deinit();
        try @import("engine.zig").visitFontRules(document, &gather);
        const same = same: {
            var position: usize = 0;
            for (self.members.items) |member| if (member.css_connected) {
                const face = (if (member.face.isLive()) hooks.fontFaceOf(member.face.instance) else null) orelse break :same false;
                if (position == gather.rules.items.len or face.css_rule != gather.rules.items[position]) break :same false;
                position += 1;
            };
            break :same position == gather.rules.items.len;
        };
        if (!same) invariant.fail(@src(), "the @font-face rules of a document are others than those that its font set was made from");
    }

    fn anyLoading(self: *const Set) bool {
        for (self.members.items) |member| if (member.state == .loading) return true;
        return false;
    }
    fn faceStatusChanged(self: *Set, face: *Face) void {
        const index = self.indexOf(face.owner) orelse return;
        if (face.status == .failure) self.noteOut(face);
        const had_loading = self.anyLoading();
        self.members.items[index].state = switch (face.status) {
            .unloaded => .idle,
            .loading => .loading,
            .loaded => .loaded,
            .failure => .failed,
        };
        if (!had_loading and face.status == .loading) {
            self.status = .loading;
            // §3.1 switch-to-loading step 3 replaces only a fulfilled ready.
            if (self.ready.fulfilled) {
                self.ready.deinit(self.owner, true);
                self.ready = .{ .slot = .{ .name = "FontFaceSet:ready" } };
            }
            self.queueEvent(.loading);
        }
        // The texts that waited for it are seen.
        if (face.status == .loaded) if (self.liveDocument()) |document| @import("../paint_timing.zig").fontCame(document);
        // The next family of the texts that chose it, or the next face of its own, may have been asked for by nobody.
        if (face.status == .failure or face.status == .loaded and face.lacks()) {
            self.othersMayBeNeeded(face);
            self.environmentChanged();
        }
        if (!self.anyLoading()) self.facesChanged();
    }
    fn noteOut(self: *Set, face: *const Face) void {
        // Whoever has it in hand gives it back to nobody.
        if (self.described) |kept| kept.noteFailed(face.owner) else self.faces_version += 1;
    }

    /// `face` has another period, while its file is on its way.
    fn periodBegins(self: *Set, face: *const Face, period: FontPeriod) void {
        // The letters that wait for it are seen from now on, in the next font.
        if (period != .failure) return if (self.liveDocument()) |document| window_documents.requestRendering(document);
        // The texts have another face of its family, or the next family, which may have been asked for by nobody.
        self.noteOut(face);
        self.othersMayBeNeeded(face);
        self.environmentChanged();
    }

    /// The document may have become busy with its fonts again: its style sheets,
    /// its styles. A worker's set has no document. The next frame says when it is
    /// not (`environmentReady`), and looks at no text for it (`othersMayBeNeeded`).
    pub fn environmentChanged(self: *Set) void {
        if (self.retired) return;
        self.environment_pending = true;
        const document = self.liveDocument() orelse return;
        const resources = self.resourcesOf(document) orelse return;
        resources.set_waits = true;
        resources.pending = true;
        window_documents.requestRendering(document);
    }

    /// Some text may need a face that nobody has asked for: the set has others than it had, or one of them could not be had. (One that has loaded is asked for
    /// already, and a style sheet that brings none says nothing here: each had every element of the page looked at, GitHub #1332.) `face`: the one that came, went
    /// or failed, which the texts of its family need, or needed; null where it is not known.
    fn othersMayBeNeeded(self: *Set, face: ?*const Face) void {
        if (self.retired) return;
        const resources = self.resourcesOf(self.liveDocument() orelse return) orelse return;
        // Nobody looked at the texts that came since.
        if (!resources.font_interested) self.named.forget(self.allocator);
        resources.font_interested = self.members.items.len != 0;
        if (face) |one| if (self.named.whole and !self.isNamed(one)) return;
        resources.touchTexts();
    }

    /// Whether some text names the family of `face`.
    fn isNamed(self: *const Set, face: *const Face) bool {
        var room: std.heap.ArenaAllocator = .init(self.allocator);
        defer room.deinit();
        var stream = Stream.init(face.getDescriptor("font-family"));
        const family = (readFamily(room.allocator(), &stream) catch return true) orelse return true;
        return self.named.has(family.name);
    }

    /// What `document`, whose set this is, looks for its images and fonts with.
    fn resourcesOf(self: *Set, document: *runtime.Instance) ?*@import("resource_loading.zig").State {
        const style = hooks.engineOf(document) orelse return null;
        const resources = style.ensureResourceState(document) catch return null;
        resources.font_set = self.owner;
        resources.font_set_generation = self.generation;
        return resources;
    }

    /// The set has other faces, or one of its faces is no longer on its way.
    ///
    /// Font Loading 3 §3, "pending on the environment", asks of a document - it loads, its style sheets, its layout - so by
    /// the text no worker's set ever goes from pending to not pending, and its first [[ReadyPromise]] is fulfilled only once a
    /// font that is in the set has loaded: Chrome 160's and Firefox 162's `self.fonts.ready` never answers in a worker whose
    /// set is empty or got only faces that had loaded. §3.4 has it that a callback of `ready` "will always get called, even
    /// when no font loads occur because the fonts in question are already loaded", and a page's set does so. Golden rule 2:
    /// a worker's set is as far as its faces are (docs/deviations.md; GitHub #977).
    fn facesChanged(self: *Set) void {
        self.environmentChanged();
        if (!self.realm.isWindow()) self.environmentReady();
    }

    pub fn environmentReady(self: *Set) void {
        if (self.retired or self.anyLoading()) return;
        if (self.liveDocument()) |document| {
            // Font Loading 3 §3, pending on the environment. Browser probe
            // 2026-10-22 (Q50; integrator-probes-1022b/results/ready-*.json):
            // Chrome/Safari wait for window load; Firefox allows interactive.
            // Follow the observed majority, including an unrelated slow img.
            if ((interfaces.Document.get_readyState(document) catch return) != ._complete_) return;
            if (@import("../style_sheet_owners.zig").delaysLoadEvent(document)) return;
            // The look that is over now has work for the next frame: a font that it had loaded at once is in the lengths that are made of its figures. That frame may
            // find no element to look at, and none looks for the set's sake unless this says so: `ready` was never settled then.
            if (self.resourcesOf(document)) |resources| if (resources.pending) {
                resources.set_waits = true;
                return;
            };
        }
        self.environment_pending = false;
        const was_loading = self.status == .loading;
        self.status = .loaded;
        self.ready.fulfill(self.owner) catch return;
        if (was_loading) self.queueEvent(.done);
    }
    fn queueEvent(self: *Set, kind: EventTask.Kind) void {
        if (self.retired or !self.ownerLive()) return;
        // CSS Font Loading 3.1 "switch the FontFaceSet to loading" step 4 and
        // "to loaded" step 5, "queue a task": a global task given the set's
        // relevant global (lane queuetask1).
        if (self.realm.getOptionalEventLoop() == null) return;
        const task = self.allocator.create(EventTask) catch return;
        task.* = .{ .allocator = self.allocator, .target = InstanceLink.to(self.owner), .kind = kind };
        // A keep the engine could not record is not the task's to release
        // (lane traceerr1): the event is dropped, as with no memory for its
        // task.
        engine.keepPlatformObjectAliveChecked(self.owner) catch {
            self.allocator.destroy(task);
            return;
        };
        runtime.global_tasks.queueRealmGlobalTask(self.realm, .font_loading, EventTask.run, task, EventTask.drop) catch EventTask.drop(task);
    }
    const EventTask = struct {
        allocator: Allocator,
        target: InstanceLink,
        kind: Kind,
        const Kind = enum { loading, done };
        fn run(context: ?*anyopaque) void {
            const self: *EventTask = @ptrCast(@alignCast(context orelse return));
            defer drop(self);
            if (!self.target.isLive()) return;
            const set = hooks.fontSetOf(self.target.instance) orelse return;
            if (set.retired) return;
            engine.runTaskInRealm(self.target.realm, steps, self) catch {};
        }
        fn steps(context: ?*anyopaque) void {
            const self: *EventTask = @ptrCast(@alignCast(context orelse return));
            const set = hooks.fontSetOf(self.target.instance) orelse return;
            if (self.kind == .loading) {
                set.fire("loading", &.{});
                return;
            }
            var loaded: std.ArrayList(InstanceLink) = .empty;
            defer loaded.deinit(self.allocator);
            var failed: std.ArrayList(InstanceLink) = .empty;
            defer failed.deinit(self.allocator);
            for (set.members.items) |*member| {
                if (!member.face.isLive()) continue;
                switch (member.state) {
                    .loaded => loaded.append(self.allocator, member.face) catch return,
                    .failed => failed.append(self.allocator, member.face) catch return,
                    else => continue,
                }
                member.state = .idle;
            }
            set.fire("loadingdone", loaded.items);
            // Dispatch can remove members or destroy a realm. The snapshots
            // are weak generation links; fire filters both life and membership.
            if (failed.items.len != 0 and self.target.isLive()) {
                const current = hooks.fontSetOf(self.target.instance) orelse return;
                if (!current.retired) current.fire("loadingerror", failed.items);
            }
        }
        fn drop(context: ?*anyopaque) void {
            const self: *EventTask = @ptrCast(@alignCast(context orelse return));
            if (self.target.isLive()) engine.releasePlatformObject(self.target.instance);
            self.allocator.destroy(self);
        }
    };
    fn fire(self: *Set, name: []const u8, candidates: []const InstanceLink) void {
        // Nobody listens in a realm that waits for its context: a set of fonts has no
        // handlers in the markup.
        if (self.realm.waitsForEngine()) return;
        var members: std.ArrayList(*runtime.Instance) = .empty;
        defer members.deinit(self.allocator);
        for (candidates) |face| if (face.isLive() and self.indexOf(face.instance) != null) {
            members.append(self.allocator, face.instance) catch return;
        };
        const event = interfaces.FontFaceSetLoadEvent.call_constructor(self.realm, .initInterned(name), .{ .was_passed = true, .value = .{ .base = .{}, .fontfaces = members.items } }) catch return;
        const generation = runtime.SlabAllocator.generationOf(event);
        defer event.releaseIfUnwrapped(generation);
        _ = @import("../fire_event.zig").dispatchTrusted(self.owner, event) catch {};
    }
};

/// One §3.2 wait-for-all. The Set owns one ref while attached; each
/// successful reaction attachment owns one. Like Navigation.Wait, a setup
/// hold keeps the record alive while attachments can fail. Storage uses the
/// realm allocator, never the Set registry's arena (row131 Q14).
const SetLoad = struct {
    allocator: Allocator,
    refs: usize = 1,
    owner: *runtime.Instance,
    generation: u64,
    realm: runtime.Context,
    result_realm: runtime.Context,
    capability: ?engine.PromiseCapability,
    entries: []LoadReaction,
    results: ?[]?engine.Owned = null,
    remaining: usize,
    attached: bool = false,
    kept: bool = false,
    canceled: bool = false,

    fn create(set: *Set, result_realm: runtime.Context, capability: engine.PromiseCapability, faces: []const InstanceLink) Allocator.Error!*SetLoad {
        const allocator = set.allocator;
        const self = try allocator.create(SetLoad);
        errdefer allocator.destroy(self);
        const entries = try allocator.alloc(LoadReaction, faces.len);
        self.* = .{
            .allocator = allocator,
            .owner = set.owner,
            .generation = set.generation,
            .realm = set.realm,
            .result_realm = result_realm,
            .capability = capability,
            .entries = entries,
            .remaining = entries.len,
        };
        for (entries, faces, 0..) |*entry, face, index|
            entry.* = .{ .load = self, .index = index, .face = face };
        return self;
    }

    fn retain(self: *SetLoad) void {
        self.refs += 1;
    }
    fn release(self: *SetLoad) void {
        self.refs -= 1;
        if (self.refs != 0) return;
        std.debug.assert(!self.attached and !self.kept and self.capability == null and self.results == null);
        for (self.entries) |entry| std.debug.assert(entry.root == null and entry.promise == null);
        self.allocator.free(self.entries);
        self.allocator.destroy(self);
    }
    fn ownerLive(self: *const SetLoad) bool {
        return self.realm.hasEngine() and runtime.SlabAllocator.generationOf(self.owner) == self.generation;
    }
    fn current(self: *const SetLoad) bool {
        return self.attached and !self.canceled and self.ownerLive();
    }

    fn start(self: *SetLoad) !void {
        var retired_face = false;
        // Q14: acquire every face before starting ANY face or reacting to
        // a promise. Requested duplicate faces each have an owned slot.
        for (self.entries) |*entry| {
            if (!self.current()) return;
            if (!entry.face.isLive()) {
                retired_face = true;
                continue;
            }
            const root = try engine.retainValue(self.realm, .{ .instance = entry.face.instance });
            if (!self.current()) {
                root.release();
                return;
            }
            entry.root = root;
        }
        // §3.2 step 4.1, Q24: start all faces synchronously, BEFORE 4.2's
        // promise reactions. The generated FontFace interface is the API.
        for (self.entries) |*entry| {
            if (!self.current()) return;
            // Q47: a previous face's resolution may run an author then
            // getter and retire this face's realm. A root keeps its wrapper,
            // not a native instance after that realm has ended.
            if (!entry.face.isLive()) {
                retired_face = true;
                continue;
            }
            const promise: engine.Owned = .{ .value = try interfaces.FontFace.call_load(entry.face.instance) };
            if (!self.current()) {
                promise.release();
                return;
            }
            entry.promise = promise;
        }
        if (retired_face) {
            // Q47: all later live faces still load, but a retired face
            // cannot finish wait-for-all. Q48 preserves its handled state
            // for each live promise this record obtained, without reactions.
            for (self.entries, 0..) |entry, index| {
                if (!self.current()) return;
                if (!entry.face.isLive()) continue;
                const promise = entry.promise orelse continue;
                // Repeated family names can yield the same stored promise.
                // Mark each distinct live promise once, without saved state.
                const already_handled = for (self.entries[0..index]) |previous| {
                    if (!previous.face.isLive()) continue;
                    const earlier = previous.promise orelse continue;
                    if (engine.sameValue(self.realm, earlier.borrow(), promise.borrow())) break true;
                } else false;
                if (!already_handled) engine.markPromiseAsHandled(self.realm, promise.borrow());
            }
            self.cancel();
            return;
        }
        for (self.entries) |*entry| {
            if (!self.current()) return;
            // A local root protects the borrowed input across an engine
            // call even if that call cancels this whole record reentrantly.
            const promise = entry.promise.?;
            entry.promise = null;
            defer promise.release();
            self.retain();
            engine.reactToPromise(self.realm, promise.borrow(), &LoadReaction.steps, entry) catch |err| {
                self.release(); // Failure did not take callback ownership.
                return err;
            };
        }
    }

    /// Idempotent cleanup. No script runs while the teardown hold protects
    /// the native list and root releases; promise settlement is elsewhere.
    fn finishPending(self: *SetLoad) void {
        self.retain();
        defer self.release();
        const hold = engine.holdTeardowns(if (self.ownerLive()) self.realm else null);
        defer hold.release();
        self.canceled = true;
        if (self.attached and self.ownerLive()) {
            if (hooks.fontSetOf(self.owner)) |set| set.detachPendingLoad(self);
        }
        if (self.capability) |capability| {
            self.capability = null;
            var owned = capability;
            engine.releasePromiseCapability(&owned);
        }
        if (self.results) |results| {
            self.results = null;
            self.releaseResults(results);
        }
        for (self.entries) |*entry| {
            if (entry.promise) |promise| {
                entry.promise = null;
                promise.release();
            }
            if (entry.root) |root| {
                entry.root = null;
                root.release();
            }
        }
        if (self.kept) {
            self.kept = false;
            if (self.ownerLive()) engine.releasePlatformObject(self.owner);
        }
    }
    fn cancel(self: *SetLoad) void {
        self.finishPending();
    }
    fn releaseResults(self: *SetLoad, results: []?engine.Owned) void {
        for (results) |result| if (result) |owned| owned.release();
        self.allocator.free(results);
    }

    fn settle(self: *SetLoad, value: runtime.JSValue, rejected: bool) !void {
        if (!self.current()) return;
        if (!self.result_realm.hasEngine()) {
            self.cancel();
            return;
        }
        // A resolve can read an author-defined `then`. The capability is
        // local during that call; reentrant discard cannot release it.
        var capability = self.capability orelse return;
        self.capability = null;
        defer engine.releasePromiseCapability(&capability);
        defer self.finishPending();
        if (rejected) try engine.rejectPromise(&capability, value) else try engine.resolvePromise(&capability, value);
    }

    fn fulfillAll(self: *SetLoad) !void {
        if (!self.result_realm.hasEngine()) {
            self.cancel();
            return;
        }
        // §3.2 step 4.2: return the ordered fulfillment values. Own them
        // locally across sequence creation and promise resolution, which
        // may reenter and cancel the record. No borrowed Global dangles.
        const roots = self.results.?;
        self.results = null;
        defer self.releaseResults(roots);
        const values_for_array = try self.allocator.alloc(runtime.JSValue, roots.len);
        defer self.allocator.free(values_for_array);
        for (roots, values_for_array) |root, *value| value.* = root.?.borrow();
        const array = try engine.createSequenceOfValues(self.result_realm, values_for_array);
        defer array.release();
        if (self.current()) try self.settle(array.borrow(), false);
    }
};

const LoadReaction = struct {
    load: *SetLoad,
    index: usize,
    face: InstanceLink,
    root: ?engine.Owned = null,
    promise: ?engine.Owned = null,

    const steps: engine.PromiseReactionSteps = .{ .fulfilled = fulfilled, .rejected = rejected, .dropped = dropped };

    fn fulfilled(data: ?*anyopaque, value: runtime.JSValue) void {
        const self: *LoadReaction = @ptrCast(@alignCast(data.?));
        const load = self.load;
        defer load.release();
        if (!load.current()) return;
        if (load.results == null) {
            const results = load.allocator.alloc(?engine.Owned, load.entries.len) catch {
                // Row131 Q40 / Navigation.Wait: callback OOM abandons the
                // record without allocating an invented rejection reason.
                load.cancel();
                return;
            };
            @memset(results, null);
            load.results = results;
        }
        const owned = engine.retainValue(load.realm, value) catch {
            // Q40: same cleanup if retaining the engine result fails.
            load.cancel();
            return;
        };
        if (!load.current()) {
            owned.release();
            return;
        }
        std.debug.assert(load.results.?[self.index] == null);
        load.results.?[self.index] = owned;
        load.remaining -= 1;
        if (load.remaining == 0) load.fulfillAll() catch {
            // Q40: local result roots unwind before cancellation releases
            // the capability, faces and set; later reactions only unref.
            load.cancel();
        };
    }

    fn rejected(data: ?*anyopaque, reason: runtime.JSValue) void {
        const self: *LoadReaction = @ptrCast(@alignCast(data.?));
        const load = self.load;
        defer load.release();
        if (load.current()) load.settle(reason, true) catch {};
    }

    fn dropped(data: ?*anyopaque) void {
        const self: *LoadReaction = @ptrCast(@alignCast(data.?));
        const load = self.load;
        load.cancel();
        load.release();
    }
};
