//! HTML §4.8.4.3.3: a Document's list of available images.
//!
//! This contains completed images, never pending requests. Its key is not
//! the CSS resource-fetch key. Entries created by this document have the
//! ignore-higher-layer-caching flag set (update-image-data step 27).
//! Nothing copies entries across documents or clears that flag here.
//!
//! And what those images keep (GitHub #1175). "User agents may also remove
//! images from such lists at any time (e.g. to save memory)" (HTML
//! 4.8.4.3.9). Read on 2026-12-24, the engines differ:
//!
//! - WebKit has one capacity for what pages use and what they do not. Over it,
//!   the pixels of what is in use go, those read longest ago first and none
//!   that was read in the last second (loader/cache/MemoryCache.cpp
//!   `pruneLiveResourcesToSize`, `cMinDelayBeforeLiveDecodedPrune`); of what is
//!   not in use first the pixels, then the entry (`pruneDeadResourcesToSize`).
//! - Gecko keeps 20 MB of encoded images that nothing uses (`image.cache.size`,
//!   image/imgLoader.cpp `CheckCacheLimits`), and pixels apart, up to a quarter
//!   of the machine's memory: the locked ones, of images that are shown, stay;
//!   the others go a minute after their last use (image/SurfaceCache.cpp).
//! - Blink's cache holds its resources weakly (platform/loader/fetch/
//!   memory_cache.h), so an image that nothing uses goes with a collection;
//!   pixels are the compositor's (cc/tiles/software_image_decode_cache.cc).
//!
//! Crane paints nothing, so no image is on show and pixels are asked for by
//! decode() and by canvases alone. It takes Gecko's separation and WebKit's
//! order: a document's list has room for `Cache.most_unheld` encoded bytes of
//! the images that nothing else holds, the ones let go of last; a Browser has
//! room for `Pixels.most` bytes of pixels, those asked for last and those in
//! use; and an image gets its pixels from its encoded bytes again. The engine is
//! told of what elements hold (`Image.tell`), so that it collects what a page
//! dropped.
const std = @import("std");
const platform = @import("platform");
const fetch = @import("fetch");
const mimesniff = @import("mimesniff");
const origin_record = @import("../origin_record.zig");
const image_decodes = @import("../image_decodes.zig");
const KeptDrawing = @import("../kept_drawing.zig").KeptDrawing;
const raster = @import("raster");
const invariant = @import("invariant");
const tombstones = @import("infra").tombstones;
const Allocator = std.mem.Allocator;
const log = std.log.scoped(.available_images);

/// Crane's existing per-image limits (platform decision 19): 32768 pixels
/// a side and 2^26 pixels (256 MiB RGBA8).
const image_limits: platform.ImageLimits = .{ .max_dimension = 1 << 15, .max_pixels = 1 << 26 };

/// The image that `response` brought, as far as its header: its size and its
/// encoded bytes, whose pixels are decoded when something needs them
/// (`Image.decodeNow`, img.decode()'s job) [ruling imgdecode1-1]. HTML
/// update the image data, step 30: "the user agent is able to determine
/// image request's image's width and height" - or that "the image is
/// corrupted in some fatal way such that the image dimensions cannot be
/// obtained" (null). That is all its load or error event waits for, in the
/// browsers too: Blink's DeferredImageDecoder::SetDataInternal feeds only
/// its metadata decoder (IsSizeAvailable) and decodes when drawn; Gecko's
/// RasterImage::OnImageDataComplete fires the load event once its metadata
/// decode has the size (NotifyForLoadEvent); WebKit's ImageLoader::
/// notifyFinished dispatches load with no decode. The platform's
/// decodeImageMetadata fails exactly where its decodeImage would, so an
/// image this returns is one the decode returns, partial or whole.
///
/// The type is MIME Sniffing's; status codes do not decide image validity.
/// AsyncFetch's unfiltered body remains usable by a no-CORS image; its opaque
/// type preserves canvas taint. The image is `element`'s Browser's
/// (runtime.allocatorOf: the general allocator its decode thread may use).
///
/// The response ends with this: the image has its body's bytes, and no copy
/// of them, a photograph's being megabytes.
pub fn decodeResponse(response: *const fetch.internal.InternalResponse, element: *runtime.Instance) ?*Image {
    const allocator = runtime.allocatorOf(element);
    const mime, const size = readHeader(response, allocator) orelse return null;
    defer allocator.free(mime);
    const body = response.body.?;
    const encoded = if (runtime.isScopeAllocator(element, body.allocator)) taken: {
        const bytes = body.takeBytes() catch return null;
        break :taken Encoded.of(allocator, bytes, mime) catch {
            allocator.free(bytes);
            return null;
        };
    } else Encoded.create(allocator, body.getBytes(), mime) catch return null;
    defer encoded.release();
    const is_ours = isOurs(response);
    encoded.is_foreign = !is_ours;
    return Image.create(allocator, .{
        .width = size.width,
        .height = size.height,
        .sizeless = size.sizeless,
        .ratio = size.ratio,
        .lacks = size.lacks,
        .is_sideways = size.is_sideways and is_ours,
        .seen = .{ size.seen_width, size.seen_height },
        .cors_same_origin = is_ours,
        .encoded = encoded,
        // HTML decode() step 2.3: "decoding does not need to be performed
        // for this image (for example because it is a vector graphic)".
        .vector = isVector(mime),
        .memory = &runtime.BrowserScope.ofInstance(element).dom_memory,
    }) catch null;
}

/// Whether the page may read what is in `response`.
fn isOurs(response: *const fetch.internal.InternalResponse) bool {
    return response.response_type != .@"opaque" and response.response_type != .opaqueredirect;
}

/// The type of the image that `response` brought, as MIME Sniffing determines it, OWNED, and what the platform reads in its header; null where it
/// brought none that the platform can decode.
fn readHeader(response: *const fetch.internal.InternalResponse, allocator: Allocator) ?struct { []const u8, platform.ImageMetadata } {
    if (platform.capabilities.image_decoding == .unsupported) return null;
    if (response.response_type == .@"error") return null;
    const body = response.body orelse return null;
    var supplied = fetch.internal.mime.extractMimeType(allocator, &response.header_list) catch return null;
    defer if (supplied) |*mime| mime.deinit();
    return readBytes(allocator, supplied, body.getBytes());
}

/// The same of `bytes` whose supplied type is `supplied`.
fn readBytes(allocator: Allocator, supplied: ?mimesniff.MimeType, bytes: []const u8) ?struct { []const u8, platform.ImageMetadata } {
    // MIME Sniffing §5.2: inspect at most the resource header (1445 bytes).
    const header = bytes[0..@min(bytes.len, 1445)];
    var computed = (mimesniff.sniffInImageContext(allocator, supplied, header) catch return null) orelse return null;
    defer computed.deinit();
    const mime = mimesniff.serializeMimeTypeToBytes(allocator, computed) catch return null;
    const size = platform.decodeImageMetadata(platform.Str.from(mime), platform.Bytes.from(bytes), image_limits) catch {
        allocator.free(mime);
        return null;
    };
    return .{ mime, size };
}

/// The image that a `data:` address holds, OWNED: for who draws a file that loads nothing but what it brings with it (SVG 2 2.6.4). Null for any other
/// address, and for one that is no image.
pub fn ofData(allocator: Allocator, address: []const u8) ?*Image {
    if (platform.capabilities.image_decoding == .unsupported) return null;
    var read = (fetch.algorithms.processDataUrl(allocator, std.mem.trim(u8, address, " \t\n\r\x0C")) catch return null) orelse return null;
    defer read.deinit();
    var supplied = mimesniff.parseMimeType(allocator, read.mime_type) catch return null;
    defer if (supplied) |*mime| mime.deinit();
    const mime, const size = readBytes(allocator, supplied, read.body) orelse return null;
    defer allocator.free(mime);
    const encoded = Encoded.create(allocator, read.body, mime) catch return null;
    defer encoded.release();
    return Image.create(allocator, .{ .width = size.width, .height = size.height, .sizeless = size.sizeless, .ratio = size.ratio, .lacks = size.lacks, .is_sideways = size.is_sideways, .seen = .{ size.seen_width, size.seen_height }, .cors_same_origin = true, .encoded = encoded, .vector = isVector(mime) }) catch null;
}

/// How large an image is, for who keeps nothing else of it.
pub const Size = struct {
    metadata: platform.ImageMetadata,
    /// An SVG: no resolution of a raster is its natural one.
    vector: bool,

    /// Its width and height in CSS pixels, at a density of one.
    pub fn seen(self: *const Size) [2]f64 {
        const its = &self.metadata;
        return if (its.seen_width > 0) .{ @floatFromInt(its.seen_width), @floatFromInt(its.seen_height) } else .{ @floatFromInt(its.width), @floatFromInt(its.height) };
    }
};

/// How large the image is that `response` brought (`decodeResponse`); null where there is none.
pub fn sizeOfResponse(response: *const fetch.internal.InternalResponse, allocator: Allocator) ?Size {
    const mime, var metadata = readHeader(response, allocator) orelse return null;
    defer allocator.free(mime);
    if (!isOurs(response)) metadata.is_sideways = false;
    return .{ .metadata = metadata, .vector = isVector(mime) };
}

/// The bytes of that image, OWNED, for who draws it when somebody asks (GitHub #717); null where there is none, or no memory for it.
pub fn encodedOf(response: *const fetch.internal.InternalResponse, allocator: Allocator) ?*Encoded {
    const mime, _ = readHeader(response, allocator) orelse return null;
    defer allocator.free(mime);
    const encoded = Encoded.create(allocator, response.body.?.getBytes(), mime) catch return null;
    encoded.is_foreign = !isOurs(response);
    return encoded;
}

fn isVector(mime: []const u8) bool {
    return std.mem.eql(u8, essenceOf(mime), "image/svg+xml");
}

/// A MIME type's type and subtype (Crane passes a serialized MIME type).
fn essenceOf(mime: []const u8) []const u8 {
    const end = std.mem.indexOfScalar(u8, mime, ';') orelse mime.len;
    return std.mem.trim(u8, mime[0..end], " \t\r\n");
}

/// An image resource's bytes and its type as MIME Sniffing determined it,
/// kept until its pixels are decoded. Shared by its Image (on the agent's
/// thread) and a decode job (on the Browser's image decode thread), so
/// counted atomically; its memory is the Browser's general allocator's,
/// which every thread may free into.
pub const Encoded = struct {
    allocator: Allocator,
    refs: std.atomic.Value(u32) = .init(1),
    bytes: []u8,
    mime: []u8,
    /// When it came, by the process's clock: an animated picture is played from then on.
    came_ns: u64,
    /// From another origin, which has not said that the page may read it: `image-orientation: none` is not for it, for a page may not learn how the file is turned (no text says so; Chrome 160, Firefox 162 and Safari 27.3 have it so).
    is_foreign: bool = false,

    /// With copies of `bytes` and `mime`.
    pub fn create(allocator: Allocator, bytes: []const u8, mime: []const u8) Allocator.Error!*Encoded {
        const own = try allocator.dupe(u8, bytes);
        errdefer allocator.free(own);
        return of(allocator, own, mime);
    }

    /// With `bytes` themselves, which are `allocator`'s and the resource's from
    /// here on, unless this fails, and a copy of `mime`.
    pub fn of(allocator: Allocator, bytes: []u8, mime: []const u8) Allocator.Error!*Encoded {
        const own_mime = try allocator.dupe(u8, mime);
        errdefer allocator.free(own_mime);
        const self = try allocator.create(Encoded);
        self.* = .{ .allocator = allocator, .bytes = bytes, .mime = own_mime, .came_ns = platform.monotonicNow().ns };
        return self;
    }

    /// Any thread.
    pub fn retain(self: *Encoded) *Encoded {
        _ = self.refs.fetchAdd(1, .monotonic);
        return self;
    }

    /// Any thread.
    pub fn release(self: *Encoded) void {
        if (self.refs.fetchSub(1, .acq_rel) != 1) return;
        // `free` would write what may be megabytes once more in a build that checks.
        if (self.bytes.len != 0) self.allocator.rawFree(self.bytes, .of(u8), @returnAddress());
        self.allocator.free(self.mime);
        self.allocator.destroy(self);
    }

    /// Decode the pixels, with `allocator` (OWNED by the caller). Any
    /// thread: the platform's decodeImage is stateless.
    pub fn decode(self: *const Encoded, allocator: Allocator, colors: platform.ImageLimits.Colors) platform.ImageError!platform.DecodedImage {
        return self.decodeBy(allocator, colors, 0, false);
    }

    /// The same as somebody sees it now, in the colours of the screen: an animated picture has its first frame alone for a canvas. `as_stored`: `image-orientation: none`.
    pub fn decodeNow(self: *const Encoded, allocator: Allocator, as_stored: bool) platform.ImageError!platform.DecodedImage {
        return self.decodeBy(allocator, .srgb, self.playedFor(), as_stored);
    }

    /// How long it has been played, in ms: what an animated picture shows is by that.
    pub fn playedFor(self: *const Encoded) u64 {
        return (platform.monotonicNow().ns -| self.came_ns) / std.time.ns_per_ms;
    }

    /// The same as it was seen when it had been played for `time`.
    pub fn decodeAt(self: *const Encoded, allocator: Allocator, as_stored: bool, time: u64) platform.ImageError!platform.DecodedImage {
        return self.decodeBy(allocator, .srgb, time, as_stored);
    }

    /// The same of an animated picture's first frame, whichever one is seen now.
    pub fn decodeFirst(self: *const Encoded, allocator: Allocator, as_stored: bool) platform.ImageError!platform.DecodedImage {
        return self.decodeBy(allocator, .srgb, 0, as_stored);
    }

    fn decodeBy(self: *const Encoded, allocator: Allocator, colors: platform.ImageLimits.Colors, time: u64, as_stored: bool) platform.ImageError!platform.DecodedImage {
        var limits = image_limits;
        limits.colors = colors;
        limits.time = time;
        limits.is_turned = !as_stored or self.is_foreign;
        return platform.decodeImage(allocator, platform.Str.from(self.mime), platform.Bytes.from(self.bytes), limits);
    }

    /// Whether somebody may see something else than the first frame, turned as the file says.
    pub fn isSeenOtherwise(self: *const Encoded, as_stored: bool) bool {
        const said = platform.decodeImageMetadata(platform.Str.from(self.mime), platform.Bytes.from(self.bytes), image_limits) catch return false;
        return said.moves or as_stored and said.is_turned and !self.is_foreign;
    }
};

/// An image request's image data, owned jointly by those that hold it and the
/// document's list: its size from its header, its encoded resource, and its
/// RGBA8 pixels - straight alpha, rows top down - while something needs them.
/// Used on its agent's thread only (`refs` is not atomic); a decode on another
/// thread works on the shared `Encoded`.
pub const Image = struct {
    allocator: Allocator,
    /// The requests, loaders and steps that hold it. The list of available
    /// images is none of them: with 0 it stands there as long as there is room
    /// (`Cache.letGo`), and in no list it is freed.
    refs: usize = 1,
    width: u32,
    height: u32,
    /// What the numbers of its pixels are: sRGB's, unless it is the wide one of another (`forCanvas`).
    space: platform.ImageSpace = .srgb,
    is_wide: bool = false,
    /// The same picture for canvases that have more colours than sRGB.
    wide: union(enum) {
        /// None has drawn it.
        unasked,
        /// Its own pixels are right there too.
        same,
        /// Held: it goes when nobody holds this image.
        other: *Image,
    } = .unasked,
    /// The file gives no size of its own, but the ratio of the default one that it has here (platform.ImageMetadata).
    sizeless: bool = false,
    ratio: f64 = 0,
    lacks: platform.ImageMetadata.Lacks = .nothing,
    is_sideways: bool = false,
    /// platform.ImageMetadata.seen_width and seen_height.
    seen: [2]u32 = .{ 0, 0 },
    /// The decoded pixels, the decode's own allocation, adopted with no copy;
    /// empty while it has none: not decoded yet, a decode that failed, or gone
    /// for others (`Pixels`).
    pixels: []u8 = &.{},
    cors_same_origin: bool,
    /// How the decode ended, once `decoded`.
    status: platform.ImageDecodeStatus = .complete,
    empty: bool = false,
    /// Its numbers are not those of its file, which means other colours by them (platform.DecodedImage).
    converted: bool = false,
    /// Whether it has been decoded - or a decode failed (`failed`): what is
    /// said of the decode stays known when the pixels go.
    decoded: bool,
    /// The decode failed although the header was good (no memory): the
    /// image does not decode, and draws as nothing.
    failed: bool = false,
    /// A vector graphic (SVG): decode() needs no decoding.
    vector: bool = false,
    /// The encoded resource. Null: it was made of pixels, which cannot go.
    encoded: ?*Encoded,
    /// Of a vector graphic, once a canvas has drawn it: the drawing itself, from which its pixels are then too (dom/kept_drawing.zig). It goes with the last one that holds the image.
    drawing: ?*KeptDrawing = null,
    /// Nobody could make one of its file.
    is_undrawable: bool = false,
    /// Its entry in a document's list.
    listed: ?Listed = null,
    /// Its place among its Browser's decoded pixels, while it has them there.
    shown: ?Shown = null,
    /// When a canvas last drew it, and until when it keeps its pixels because
    /// one draws it again and again (`Pixels.drawn`).
    drawn_at: ?i64 = null,
    in_use_until: i64 = std.math.minInt(i64),
    /// The DOM memory of its Browser (runtime.BrowserScope.dom_memory), by
    /// which the engine schedules its collections, and what it was told of
    /// this image (`tell`).
    memory: ?*runtime.gc.ExternalMemory,
    told: usize = 0,

    /// Its size and what else its header says of it.
    pub fn sizeOf(self: *const Image) Size {
        return .{ .metadata = .{
            .width = self.width,
            .height = self.height,
            .sizeless = self.sizeless,
            .ratio = self.ratio,
            .lacks = self.lacks,
            .is_sideways = self.is_sideways,
            .seen_width = self.seen[0],
            .seen_height = self.seen[1],
        }, .vector = self.vector };
    }

    const Listed = struct {
        cache: *Cache,
        /// The entry's own, borrowed.
        key: Key,
        /// Among those that nothing holds, by when they were let go of.
        older: ?*Image = null,
        newer: ?*Image = null,
    };

    const Shown = struct {
        pixels: *Pixels,
        /// By when they were last asked for.
        older: ?*Image = null,
        newer: ?*Image = null,
    };

    pub const Data = struct {
        width: u32,
        height: u32,
        sizeless: bool = false,
        ratio: f64 = 0,
        lacks: platform.ImageMetadata.Lacks = .nothing,
        is_sideways: bool = false,
        seen: [2]u32 = .{ 0, 0 },
        /// Decoded pixels, adopted on success; or none, with `encoded`.
        pixels: []u8 = &.{},
        cors_same_origin: bool,
        status: platform.ImageDecodeStatus = .complete,
        empty: bool = false,
        /// The encoded resource, retained, when the pixels are not decoded.
        encoded: ?*Encoded = null,
        vector: bool = false,
        memory: ?*runtime.gc.ExternalMemory = null,
    };

    /// Takes ownership of pixels on SUCCESS only, as the platform decoder
    /// does. The caller frees them if allocating the header fails.
    pub fn create(allocator: Allocator, data: Data) Allocator.Error!*Image {
        const self = try allocator.create(Image);
        self.* = .{
            .allocator = allocator,
            .width = data.width,
            .height = data.height,
            .sizeless = data.sizeless,
            .ratio = data.ratio,
            .lacks = data.lacks,
            .is_sideways = data.is_sideways,
            .seen = data.seen,
            .pixels = data.pixels,
            .cors_same_origin = data.cors_same_origin,
            .status = data.status,
            .empty = data.empty,
            .decoded = data.encoded == null,
            .vector = data.vector,
            .encoded = if (data.encoded) |encoded| encoded.retain() else null,
            .memory = data.memory,
        };
        self.tell();
        return self;
    }

    pub fn retain(self: *Image) *Image {
        self.refs += 1;
        if (self.refs == 1) {
            self.listed.?.cache.takeUp(self);
            self.tell();
        }
        return self;
    }

    pub fn release(self: *Image) void {
        std.debug.assert(self.refs != 0);
        self.refs -= 1;
        if (self.refs != 0) return;
        self.takeDrawing(null);
        if (self.wide == .other) self.dropWide(.unasked);
        self.tell();
        if (self.listed) |listed| listed.cache.letGo(self) else self.destroy();
    }

    fn destroy(self: *Image) void {
        invariant.assert(self.refs == 0 and self.listed == null and self.told == 0, @src());
        self.takeDrawing(null);
        self.dropPixels();
        if (self.encoded) |encoded| encoded.release();
        self.allocator.destroy(self);
    }

    /// `drawing` is this image's own from now on, or it has none; the one before goes, and the pixels that were not made of `drawing`.
    pub fn takeDrawing(self: *Image, drawing: ?*KeptDrawing) void {
        if (self.drawing == null and drawing == null) return;
        if (self.drawing) |own| own.destroy();
        self.drawing = drawing;
        if (drawing != null and self.pixels.len != 0) self.dropPixels() else self.tell();
    }

    /// The bytes it keeps.
    fn bytes(self: *const Image) usize {
        return self.pixels.len + if (self.encoded) |encoded| encoded.bytes.len else 0;
    }

    /// The engine hears of what it keeps while something holds it, for a
    /// collection may free that; what only the list holds, none would. Called
    /// wherever either has changed.
    fn tell(self: *Image) void {
        const memory = self.memory orelse return;
        const block = runtime.gc.ExternalMemory.blockBytes;
        // (The file is the one's whose wide one it is.)
        const file = if (self.is_wide) null else self.encoded;
        const now = if (self.refs == 0) 0 else block(self.pixels.len) + (if (file) |encoded| block(encoded.bytes.len) else 0) + if (self.drawing) |drawing| drawing.bytes() else 0;
        if (now > self.told) memory.add(now - self.told) else if (now < self.told) memory.sub(self.told - now);
        self.told = now;
    }

    /// What the engine was told of it, when it goes with the one that holds
    /// it; else 0.
    pub fn ofOneHolder(self: *const Image) usize {
        if (self.refs != 1) return 0;
        return self.told + if (self.wide == .other) self.wide.other.ofOneHolder() else 0;
    }

    /// Adopt a decode's outcome - its pixels (allocated with this image's
    /// allocator) or its failure - unless it has pixels already, when the
    /// duplicate is freed. `room` is its Browser's.
    pub fn install(self: *Image, room: ?*Pixels, outcome: platform.ImageError!platform.DecodedImage) void {
        if (!self.needsPixels()) {
            if (outcome) |image| image.free(self.allocator) else |_| {}
            return;
        }
        if (outcome) |image| {
            if (image.width == self.width and image.height == self.height) {
                self.pixels = @constCast(image.pixels.slice());
                self.space = image.space;
                self.status = image.status;
                self.empty = image.empty;
                self.converted = image.converted;
            } else {
                // decodeImageMetadata's contract is that the header's size
                // is the decode's, and pixels of another size would be read
                // past their end: a platform that broke it decodes nothing
                // here, and says so. No built-in decoder can: each one's
                // metadata IS its decode's own header walk (kit/image_decoding,
                // kit/image_codecs), which tests/platform/imgdecode1_metadata_test.zig
                // pins at every cut of every fixture; only an adapter that
                // links out to another decoder could reach this.
                log.warn("an image decoded at {d}x{d} where its header said {d}x{d}: the platform broke decodeImageMetadata's contract; drawn as nothing", .{ image.width, image.height, self.width, self.height });
                image.free(self.allocator);
                self.failed = true;
            }
        } else |_| self.failed = true;
        self.decoded = true;
        self.tell();
        if (room) |pixels| pixels.took(self);
    }

    /// The pixels now, for a canvas that draws the image: decoded here, on the
    /// agent's thread, when it has none (Gecko decodes synchronously for a
    /// canvas draw, through RasterImage::LookupFrame with FLAG_SYNC_DECODE;
    /// Blink decodes a deferred image when it is drawn). False when the decode
    /// failed. They stay until something else is decoded: a caller takes what
    /// it needs of them before it asks for more.
    pub fn decodeNow(self: *Image, scope: *runtime.BrowserScope) bool {
        if (self.needsPixels()) image_decodes.noteAgentDecode(scope);
        const room = Pixels.of(scope) orelse return self.pixelsNow(null);
        return self.drawnNow(room);
    }

    /// `decodeNow` for a draw, in `room`.
    pub fn drawnNow(self: *Image, room: *Pixels) bool {
        room.drawn(self);
        return self.pixelsNow(room);
    }

    /// `decodeNow` in `room`; null: nobody keeps count of them.
    pub fn pixelsNow(self: *Image, room: ?*Pixels) bool {
        if (self.needsPixels()) {
            if (room) |pixels| pixels.decodes += 1;
            self.install(room, if (self.drawing) |drawing| self.drawnPixels(drawing) else self.encoded.?.decode(self.allocator, if (self.is_wide) .srgb_or_p3 else .srgb));
        } else if (room) |pixels| pixels.took(self);
        return !self.failed;
    }

    /// The pixels of `drawing` in its own size, as a decoder gives them.
    fn drawnPixels(self: *const Image, drawing: *const KeptDrawing) platform.ImageError!platform.DecodedImage {
        const all = try raster.draw(self.allocator, &drawing.list.list, .{ .width = self.width, .height = self.height, .background = null });
        return .{ .width = self.width, .height = self.height, .pixels = .from(all), .status = .complete, .empty = false };
    }

    /// The image whose pixels a canvas draws: for one that has more colours than sRGB (GitHub #2011) another one of the same file where that says any, so that this one keeps
    /// sRGB's numbers for the others (GitHub #2438), and else this one.
    pub fn forCanvas(self: *Image, has_more: bool) *Image {
        if (self.wide == .other) self.settle();
        if (!has_more or self.wide == .same) return self;
        if (self.wide == .other) return self.wide.other;
        // A drawing has sRGB's colours, and so has a file whose numbers stood as they are.
        if (self.vector or self.encoded == null or self.decoded and !self.converted) {
            self.wide = .same;
            return self;
        }
        const other = create(self.allocator, .{ .width = self.width, .height = self.height, .cors_same_origin = self.cors_same_origin, .encoded = self.encoded, .memory = self.memory }) catch return self;
        other.is_wide = true;
        other.tell();
        self.wide = .{ .other = other };
        return other;
    }

    /// Once the wide one is decoded, and has no more than sRGB: one set is enough, and this image has it from now on.
    fn settle(self: *Image) void {
        const other = self.wide.other;
        if (!other.decoded or other.failed or other.space != .srgb) return;
        if (self.needsPixels() and other.pixels.len != 0) {
            if (other.shown) |shown| shown.pixels.forget(other);
            const pixels = other.pixels;
            other.pixels = &.{};
            other.tell();
            self.install(null, .{ .width = other.width, .height = other.height, .pixels = .from(pixels), .status = other.status, .empty = other.empty, .converted = other.converted });
        }
        self.dropWide(.same);
    }

    fn dropWide(self: *Image, now: @FieldType(Image, "wide")) void {
        const before = self.wide;
        self.wide = now;
        if (before == .other) before.other.release();
    }

    /// Whether img.decode() must decode this image before it resolves: it has
    /// no pixels, and is no vector graphic.
    pub fn needsDecoding(self: *const Image) bool {
        return self.needsPixels() and !self.vector;
    }

    fn needsPixels(self: *const Image) bool {
        return self.pixels.len == 0 and self.encoded != null and !self.failed and !(self.decoded and self.empty);
    }

    /// Its pixels go, if it can make them again.
    fn dropPixels(self: *Image) void {
        if (self.shown) |shown| shown.pixels.forget(self);
        platform.DecodedImage.freePixels(self.allocator, self.pixels);
        self.pixels = &.{};
        self.tell();
    }

    /// Preserve HTMLImageElement's browser-tested partial-image contract:
    /// a truncated image with dimensions is available. Corruption that
    /// decoded no pixels makes decode() fail (lane imgpart, 2026-10-12), as
    /// does a decode that failed outright. Only once decoded.
    pub fn decodingFails(self: *const Image) bool {
        std.debug.assert(self.decoded);
        return self.failed or (self.status == .corrupt and self.empty);
    }
};

/// The decoded pixels that the images of one Browser keep, a supplement of its
/// scope on its window agent's thread. A picture's pixels are ten times its
/// bytes and more, and most pages never draw one: what an image was decoded for
/// (decode(), a canvas) is over soon, so only the ones asked for last keep
/// theirs, `most` bytes of them. The others decode again when asked.
///
/// A canvas may draw more than that in each of its frames, and would then
/// decode every one of them for every frame. So an image that is drawn twice
/// within a second is in use, and keeps its pixels for a second from then on,
/// whatever they take. (WebKit spares what was read once in the last second;
/// here that would spare all that a page decodes in one go.)
pub const Pixels = struct {
    /// What the images in it have, and the room.
    bytes: usize = 0,
    most: usize = 32 << 20,
    oldest: ?*Image = null,
    newest: ?*Image = null,
    /// The decodes that ran where the pixels were asked for.
    decodes: usize = 0,
    clock: Clock = .monotonic,

    /// The platform's, or a test's own.
    pub const Clock = union(enum) {
        monotonic,
        at: *const i64,

        fn now(self: Clock) i64 {
            return switch (self) {
                .monotonic => @intCast(platform.monotonicNow().ns),
                .at => |ns| ns.*,
            };
        }
    };

    pub fn init(_: Allocator) Pixels {
        return .{};
    }

    /// Any image left keeps what it has: nobody counts it any more.
    pub fn deinit(self: *Pixels) void {
        while (self.oldest) |image| self.forget(image);
    }

    /// `scope`'s Browser's; null when no memory is left to make it.
    pub fn of(scope: *runtime.BrowserScope) ?*Pixels {
        return scope.of(Pixels) catch null;
    }

    /// `image`'s pixels were asked for, and are there: it is the newest.
    fn took(self: *Pixels, image: *Image) void {
        if (image.shown) |shown| shown.pixels.forget(image);
        // One made of pixels keeps them, whatever comes.
        if (image.pixels.len == 0 or image.encoded == null) return;
        image.shown = .{ .pixels = self, .older = self.newest };
        if (self.newest) |before| before.shown.?.newer = image else self.oldest = image;
        self.newest = image;
        self.bytes += image.pixels.len;
        if (self.bytes <= self.most) return;
        const now = self.clock.now();
        var next = self.oldest;
        while (next) |one| {
            if (self.bytes <= self.most or one == image) return;
            next = one.shown.?.newer;
            if (one.in_use_until <= now) one.dropPixels();
        }
    }

    /// A canvas draws `image`.
    fn drawn(self: *Pixels, image: *Image) void {
        const now = self.clock.now();
        if (image.drawn_at) |before| if (now - before < std.time.ns_per_s) {
            image.in_use_until = now + std.time.ns_per_s;
        };
        image.drawn_at = now;
    }

    fn forget(self: *Pixels, image: *Image) void {
        const place = image.shown.?;
        if (place.older) |older| older.shown.?.newer = place.newer else self.oldest = place.newer;
        if (place.newer) |newer| newer.shown.?.older = place.older else self.newest = place.older;
        self.bytes -= image.pixels.len;
        image.shown = null;
    }
};

pub const CorsSetting = enum {
    none,
    anonymous,
    use_credentials,

    pub fn fromAttribute(value: ?[]const u8) CorsSetting {
        const text = value orelse return .none;
        return if (std.ascii.eqlIgnoreCase(text, "use-credentials")) .use_credentials else .anonymous;
    }
};

pub const Key = struct {
    url: []const u8,
    cors: CorsSetting = .none,
    /// Borrowed when looking up; cache entries retain it. A resolved
    /// OriginRecord preserves opaque identity; "null" strings cannot.
    origin: ?*origin_record.OriginRecord = null,

    pub fn eql(a: Key, b: Key) bool {
        if (a.cors != b.cors or !std.mem.eql(u8, a.url, b.url)) return false;
        if (a.cors == .none) return true;
        const left = a.origin orelse return false;
        const right = b.origin orelse return false;
        return origin_record.sameOrigin(.{ .serialized = left.serialized orelse "null", .record = left }, .{ .serialized = right.serialized orelse "null", .record = right });
    }

    fn owned(self: Key, allocator: Allocator) Allocator.Error!Key {
        const url = try allocator.dupe(u8, self.url);
        return .{ .url = url, .cors = self.cors, .origin = if (self.cors != .none) self.origin.?.retain() else null };
    }

    fn deinit(self: Key, allocator: Allocator) void {
        allocator.free(self.url);
        if (self.origin) |origin| origin.release();
    }
};

const KeyContext = struct {
    pub fn hash(_: KeyContext, key: Key) u64 {
        var hasher = std.hash.Wyhash.init(0);
        std.hash.autoHash(&hasher, key.url.len);
        hasher.update(key.url);
        std.hash.autoHash(&hasher, key.cors);
        if (key.cors != .none) {
            const origin = key.origin orelse return hasher.final();
            const serialized = origin.serialized orelse "null";
            if (std.mem.eql(u8, serialized, "null")) {
                std.hash.autoHash(&hasher, @intFromPtr(origin));
            } else hasher.update(serialized);
        }
        return hasher.final();
    }

    pub fn eql(_: KeyContext, a: Key, b: Key) bool {
        return a.eql(b);
    }
};

/// HTML 4.8.4.3.9: one document's list. It holds every image that a request of
/// the document holds too, and of the others the ones let go of last.
pub const Cache = struct {
    allocator: Allocator,
    entries: std.HashMapUnmanaged(Key, *Image, KeyContext, 80) = .empty,
    guard: tombstones.TombstoneGuard = .{},
    /// What the images take that nothing but the list holds, and the room for
    /// them: a page that loads the pictures of its next view ahead of time
    /// finds them again, some fifty photographs of a page's size.
    unheld_bytes: usize = 0,
    most_unheld: usize = 16 << 20,
    oldest: ?*Image = null,
    newest: ?*Image = null,

    pub fn init(allocator: Allocator) Cache {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Cache) void {
        self.clear();
        self.entries.deinit(self.allocator);
    }

    pub fn clear(self: *Cache) void {
        var iterator = self.entries.iterator();
        while (iterator.next()) |entry| {
            entry.key_ptr.deinit(self.allocator);
            const image = entry.value_ptr.*;
            image.listed = null;
            if (image.refs == 0) image.destroy();
        }
        self.entries.clearRetainingCapacity();
        self.guard.reset();
        self.oldest = null;
        self.newest = null;
        self.unheld_bytes = 0;
    }

    /// Borrowed until something lets go of an image or a cache mutation; a
    /// request retaining the image must take its own reference before
    /// releasing/replacing its old image.
    pub fn get(self: *Cache, key: Key) ?*Image {
        return self.entries.get(key);
    }

    /// HTML update-image-data step 27: the fully available image is added
    /// with ignore-higher-layer-caching SET. The caller keeps its reference.
    /// One that a list has already stays where it is.
    pub fn put(self: *Cache, key: Key, image: *Image) Allocator.Error!void {
        invariant.assert(image.refs != 0, @src());
        if (image.listed != null) return;
        if (self.entries.get(key)) |replaced| self.remove(replaced);
        const owned_key = try key.owned(self.allocator);
        errdefer owned_key.deinit(self.allocator);
        self.guard.beforeInsert(&self.entries);
        try self.entries.putNoClobber(self.allocator, owned_key, image);
        image.listed = .{ .cache = self, .key = owned_key };
    }

    /// `image` leaves the list, and is freed if nothing holds it.
    fn remove(self: *Cache, image: *Image) void {
        if (image.refs == 0) self.takeUp(image);
        const entry = self.entries.fetchRemove(image.listed.?.key).?;
        self.guard.noteRemoval(&self.entries);
        image.listed = null;
        entry.key.deinit(self.allocator);
        if (image.refs == 0) image.destroy();
    }

    /// Nothing holds `image` any more. Its pixels go at once, for a page that
    /// takes it up again does not draw it in that moment.
    fn letGo(self: *Cache, image: *Image) void {
        if (image.encoded != null) image.dropPixels();
        const place = &image.listed.?;
        place.older = self.newest;
        if (self.newest) |before| before.listed.?.newer = image else self.oldest = image;
        self.newest = image;
        self.unheld_bytes += image.bytes();
        while (self.unheld_bytes > self.most_unheld) self.remove(self.oldest.?);
    }

    /// `image` is none of those that nothing holds any more.
    fn takeUp(self: *Cache, image: *Image) void {
        const place = &image.listed.?;
        if (place.older) |older| older.listed.?.newer = place.newer else self.oldest = place.newer;
        if (place.newer) |newer| newer.listed.?.older = place.older else self.newest = place.older;
        place.older = null;
        place.newer = null;
        self.unheld_bytes -= image.bytes();
    }
};

const runtime = @import("runtime");
const element_tasks = @import("../element_tasks.zig");
const engine = @import("engine");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const document_activity = @import("../document_activity.zig");
const document_lifecycle = @import("../document_lifecycle.zig");
const same_object = @import("../same_object_cache.zig");

/// A non-img image resource (HTML image button, SVG image). The owning
/// element holds one native reference. A fetch and each queued delivery own
/// separate references, so teardown can cancel without freeing a queued
/// task's context. Pending activity keeps the element through its event.
pub const Loader = struct {
    allocator: Allocator,
    refs: usize = 1,
    element: *runtime.Instance,
    element_generation: u64,
    realm: runtime.Context,
    attached: bool = true,
    generation: u64 = 0,
    handle: ?*fetch.algorithms.AsyncFetch = null,
    kept: bool = false,
    pending: bool = false,
    /// The image that is asked for has come, or is known not to: what is left of the request is its event.
    answered: bool = false,
    abort_marked: ?u64 = null,
    document: ?*runtime.Instance = null,
    document_generation: u64 = 0,
    document_realm: ?runtime.Context = null,
    delaying_load: bool = false,
    image: ?*Image = null,
    /// The outcome fires load or error at the element (`Options.fire_events`).
    fire_events: bool = true,
    /// `Options.changed`.
    changed: ?*const fn (element: *runtime.Instance) void = null,

    pub const Options = struct {
        initiator: fetch.internal.InitiatorType,
        cors: CorsSetting = .none,
        referrer_policy: fetch.internal.ReferrerPolicy = .empty,
        /// What an address that cannot be parsed does besides taking the
        /// image away: nothing for an image button and a poster frame. SVG
        /// ImageLoader reports an asynchronous error (SVG 2 §16.1.7 invalid
        /// references).
        invalid_source: enum { ignore, queue_error } = .ignore,
        /// Fire load or error at the element when the image is in. A video's
        /// poster frame fires neither (HTML 4.8.9 "determine the element's
        /// poster frame": "If an image is thus obtained, the poster frame is
        /// that image. Otherwise, there is no poster frame.").
        fire_events: bool = true,
        /// Told when the image is in, or the element has none any more, before
        /// the event: its box may be of another size.
        changed: ?*const fn (element: *runtime.Instance) void = null,
    };

    pub fn create(element: *runtime.Instance) Allocator.Error!*Loader {
        const allocator = element.ctx.allocator;
        const self = try allocator.create(Loader);
        self.* = .{
            .allocator = allocator,
            .element = element,
            .element_generation = runtime.SlabAllocator.generationOf(element),
            .realm = element.ctx,
        };
        return self;
    }

    fn retain(self: *Loader) void {
        std.debug.assert(self.refs != 0);
        self.refs += 1;
    }

    fn release(self: *Loader) void {
        std.debug.assert(self.refs != 0);
        self.refs -= 1;
        if (self.refs != 0) return;
        std.debug.assert(self.handle == null and !self.kept);
        if (self.image) |image| image.release();
        self.allocator.destroy(self);
    }

    /// The owner has detached its pointer before calling destroy.
    pub fn destroy(self: *Loader) void {
        self.cancel();
        self.attached = false;
        self.release();
    }

    fn ownerLive(self: *const Loader) bool {
        // Realm first: its teardown may already have freed the slab ledger.
        return self.attached and self.realm.hasEngine() and
            runtime.SlabAllocator.generationOf(self.element) == self.element_generation;
    }

    fn documentLive(self: *const Loader) bool {
        const realm = self.document_realm orelse return false;
        if (!realm.hasEngine()) return false;
        const document = self.document orelse return false;
        return runtime.SlabAllocator.generationOf(document) == self.document_generation;
    }

    /// Cancel the transport and invalidate queued delivery before ending the
    /// native keep. No script runs on abort/destruction (HTML abort step 2).
    pub fn cancel(self: *Loader) void {
        self.generation +%= 1;
        self.abort_marked = null;
        if (self.handle) |handle| {
            self.handle = null;
            handle.terminate();
            self.release(); // the transport's reference; terminate has no callbacks
        }
        self.finishPending();
    }

    /// The element has no image any more, nor one on its way. Whether it had one.
    pub fn forget(self: *Loader) bool {
        self.cancel();
        const image = self.image orelse return false;
        self.image = null;
        image.release();
        return true;
    }

    fn finishPending(self: *Loader) void {
        self.pending = false;
        if (self.delaying_load) {
            self.delaying_load = false;
            if (self.documentLive()) document_lifecycle.undelayLoadEvent(self.document.?);
        }
        if (self.kept) {
            self.kept = false;
            if (self.ownerLive()) engine.releasePlatformObject(self.element);
        }
    }

    /// Whether an image may still come.
    pub fn expectsImage(self: *const Loader) bool {
        return self.pending and !self.answered;
    }

    pub fn belongsTo(self: *const Loader, document: *runtime.Instance) bool {
        return self.document == document and self.documentLive();
    }

    pub fn markAbort(self: *Loader, document: *runtime.Instance) bool {
        if (!self.pending or !self.belongsTo(document)) return false;
        self.abort_marked = self.generation;
        return true;
    }

    pub fn abortMarked(self: *Loader, document: *runtime.Instance) void {
        const marked = self.abort_marked orelse return;
        if (marked != self.generation or !self.belongsTo(document)) return;
        const expected = self.expectsImage();
        self.cancel();
        // None comes any more, and what stands in its place is shown (GitHub #1755).
        if (expected) if (self.changed) |changed| changed(self.element);
    }

    /// HTML §4.10.5.1.19 steps 1–4 / SVG 2 image fetching. The caller's
    /// trigger rules decide whether to replace a prior request.
    pub fn start(self: *Loader, input: []const u8, options: Options) !void {
        if (!self.ownerLive()) return;
        const empty = if (options.invalid_source == .queue_error)
            std.mem.trim(u8, input, " \t\n\r\x0c").len == 0
        else
            input.len == 0;
        if (empty and options.invalid_source == .ignore) return;
        self.fire_events = options.fire_events;
        self.changed = options.changed;
        const document = (try interfaces.Node.get_ownerDocument(self.element)) orelse return;
        const document_generation = runtime.SlabAllocator.generationOf(document);
        if (!document.ctx.hasEngine() or document_activity.activity(document, document_generation) == .gone) return;
        const global = (try interfaces.Document.get_defaultView(document)) orelse return;
        const parsed = if (empty) null else try @import("../encoding_parse.zig").encodingParseAndSerialize(self.element, input);
        const url = parsed orelse {
            if (options.invalid_source == .queue_error) {
                self.beginPending(document);
                if (self.image) |old| old.release();
                self.image = null;
                self.queueOutcome(null);
            } else if (self.forget()) {
                // The element names no image any more, so it shows none (GitHub #1641). HTML says it of a video ("If url is failure, then
                // return. There is no poster frame.") and of an img, whose request is broken then; of an image button it says only what is
                // fetched. Its old picture would stand for an address that the page has taken back, and nothing would ever take it away:
                // so the button has its text, as one that never had a picture. Chrome 160 and Firefox 162 show none of the three; Safari
                // 27.3 goes on showing each of them.
                if (self.changed) |changed| changed(self.element);
            }
            return;
        };
        defer self.allocator.free(url);
        const request = try fetch.internal.InternalRequest.init(self.allocator, url);
        var request_owned = true;
        defer if (request_owned) request.deinit();
        request.destination = .image;
        request.initiator_type = options.initiator;
        request.mode = if (options.cors == .none) .no_cors else .cors;
        request.credentials_mode = if (options.cors == .anonymous) .same_origin else .include;
        request.use_url_credentials = true;
        request.referrer_policy = options.referrer_policy;
        var client = try @import("../global_settings.zig").requestClient(global);
        defer client.deinit();
        try fetch.internal.populateRequestFromClient(request, client.request);

        self.beginPending(document);
        self.retain(); // the transport, through finished/gone or explicit cancellation
        request_owned = false;
        self.handle = fetch.algorithms.AsyncFetch.start(self.allocator, request, .{}, @import("../agent_fetches.zig").of(self.realm), .{
            .context = self,
            .done = done,
            .alive = alive,
            .gone = gone,
            .finished = finished,
        }) catch |err| {
            self.release();
            self.queueOutcome(null);
            return err;
        };
    }

    /// Both a transport completion and an invalid SVG reference deliver a
    /// task. Keep the element and its load delay until that delivery ends.
    fn beginPending(self: *Loader, document: *runtime.Instance) void {
        self.cancel();
        self.document = document;
        self.document_generation = runtime.SlabAllocator.generationOf(document);
        self.document_realm = document.ctx;
        self.pending = true;
        self.answered = false;
        // A keep the engine could not record is not taken (lane traceerr1):
        // the load still runs, and `alive` asks for the element's life
        // before each delivery.
        self.kept = if (engine.keepPlatformObjectAliveChecked(self.element)) |_| true else |_| false;
        self.delaying_load = true;
        document_lifecycle.delayLoadEvent(document);
    }

    fn alive(context: *anyopaque) bool {
        const self: *Loader = @ptrCast(@alignCast(context));
        return self.ownerLive() and self.documentLive() and
            document_activity.activity(self.document.?, self.document_generation) != .gone;
    }

    fn gone(context: *anyopaque) void {
        const self: *Loader = @ptrCast(@alignCast(context));
        self.handle = null;
        self.generation +%= 1;
        self.finishPending();
        self.release();
    }

    fn finished(context: *anyopaque) void {
        const self: *Loader = @ptrCast(@alignCast(context));
        self.handle = null;
        self.release();
    }

    fn done(context: *anyopaque, outcome: fetch.algorithms.FetchError!fetch.algorithms.FetchResult) void {
        const self: *Loader = @ptrCast(@alignCast(context));
        var decoded: ?*Image = null;
        if (outcome) |result| {
            var owned = result;
            defer owned.deinit();
            if (self.ownerLive()) decoded = decodeResponse(result.response, self.element);
        } else |_| {}
        if (!self.ownerLive()) {
            if (decoded) |image| image.release();
            return;
        }
        self.queueOutcome(decoded);
    }

    fn queueOutcome(self: *Loader, image: ?*Image) void {
        if (self.realm.getOptionalEventLoop() == null) {
            if (image) |value| value.release();
            self.finishPending();
            return;
        }
        const delivery = self.allocator.create(Delivery) catch {
            if (image) |value| value.release();
            self.finishPending();
            return;
        };
        self.retain();
        delivery.* = .{ .loader = self, .generation = self.generation, .image = image };
        // HTML image buttons: user interaction task source; SVG image / video
        // poster completion: networking task source.
        const source: runtime.EventLoopTask.Source = if (self.element.implements(interfaces.HTMLInputElement.State)) .user_interaction else .networking;
        // HTML 4.10.5.1.19 image button: "queue an element task on the user
        // interaction task source given the input element" - an element task
        // (element_tasks, [ruling queuetask1-3]), as the SVG image's and the
        // video poster's networking task given their element.
        element_tasks.queueElementTask(self.element, source, Delivery.run, delivery, Delivery.drop) catch Delivery.drop(delivery);
    }

    const Delivery = struct {
        loader: *Loader,
        generation: u64,
        image: ?*Image,

        fn current(self: *const Delivery) bool {
            return self.loader.ownerLive() and self.loader.generation == self.generation;
        }

        fn deinit(self: *Delivery) void {
            const loader = self.loader;
            if (self.image) |image| image.release();
            loader.allocator.destroy(self);
            loader.release();
        }

        fn drop(context: ?*anyopaque) void {
            const self: *Delivery = @ptrCast(@alignCast(context.?));
            defer self.deinit();
            if (self.current()) self.loader.finishPending();
        }

        fn run(context: ?*anyopaque) void {
            const self: *Delivery = @ptrCast(@alignCast(context.?));
            defer self.deinit();
            if (!self.current()) return;
            defer if (self.current()) self.loader.finishPending();
            if (self.loader.image) |old| old.release();
            self.loader.image = if (self.image) |image| image.retain() else null;
            self.loader.answered = true;
            if (self.loader.changed) |changed| changed(self.loader.element);
            engine.runTaskInRealm(self.loader.realm, steps, self) catch {};
        }

        fn steps(context: ?*anyopaque) void {
            const self: *Delivery = @ptrCast(@alignCast(context.?));
            if (!self.current() or !self.loader.fire_events) return;
            const element = self.loader.element;
            const event = interfaces.Event.call_constructor(element.ctx, runtime.DOMString.initInterned(if (self.image != null) "load" else "error"), webidl.Opt(@import("dictionaries").EventInit).notPassed()) catch return;
            const generation = runtime.SlabAllocator.generationOf(event);
            defer event.releaseIfUnwrapped(generation);
            _ = @import("../fire_event.zig").dispatchTrusted(element, event) catch {};
        }
    };
};
