//! What is seen of the boxes of a document (protocol 6.9 LayoutSource.paint, textLook, fontFile; GitHub #717): whose style a box has, which element has the background of
//! the page, what picture is in an element or behind an address, and what lines go under a text. How a background or a border looks is src/picture/box's.
//!
//! It is asked while a picture is made (`Picturing`), and at no other time.

const std = @import("std");
const dropping = @import("dropping");
const css = @import("css");
const engine = @import("engine");
const platform = @import("platform");
const runtime = @import("runtime");
const sorting = @import("sorting");
const box_picture = @import("box_picture");
const bridge = @import("instance_bridge.zig");
const canvas_path = @import("canvas_path.zig");
const clip_shapes = @import("clip_shapes.zig");
const control_paint = @import("control_paint.zig");
const descendant_elements = @import("descendant_elements.zig");
const document_lifecycle = @import("document_lifecycle.zig");
const element_data = @import("element_data.zig");
const highlight_paint = @import("highlight_paint.zig");
const html_pseudo_classes = @import("html_pseudo_classes.zig");
const canvas_colors = @import("canvas_colors.zig");
const image_sources = @import("image_sources.zig");
const interfaces = @import("interfaces");
const node_holds = @import("node_holds.zig");
const print_marks = @import("print_marks.zig");
const layout_source = @import("layout_source.zig");
const generated_pictures = @import("style/generated_pictures.zig");
const generated_text = @import("style/generated_text.zig");
const available_images = @import("style/available_images.zig");
const resource_loading = @import("style/resource_loading.zig");
const refcount = @import("refcount.zig");
const view_transitions = @import("view_transitions.zig");
const visited_links = @import("visited_links.zig");
const font_loading = @import("style/font_loading.zig");
const style_engine = @import("style/engine.zig");
const svg_fragments = @import("svg_fragments.zig");
const svg_resources = @import("style/svg_resources.zig");
const svg_filter = @import("svg_filter.zig");
const svg_geometry = @import("svg_geometry.zig");
const svg_picture = @import("svg_picture.zig");
const svg_reflection = @import("svg_reflection.zig");
const svg_values = @import("svg_values.zig");
const NodeBase = @import("node_base.zig").NodeBase;

const Allocator = std.mem.Allocator;
const ComputedStyle = css.computed_style.ComputedStyle;
const Instance = runtime.Instance;
const Longhand = css.properties.Longhand;
const Source = layout_source.Source;
const dl = platform.display_list;

pub const Error = style_engine.Error || error{TooLarge};

/// What a list has beside its own memory that is kept while the page goes on (view_transition_pictures.zig): the files of its pictures, which nobody decodes until it is drawn, and the fonts of its
/// letters. In the list a picture that waits is one pixel.
pub const Held = struct {
    allocator: Allocator,
    files: std.ArrayList(File) = .empty,
    fonts: std.AutoArrayHashMapUnmanaged(*font_loading.LoadedFont, void) = .empty,

    /// `time`: for how long it had been played.
    pub const File = struct { image: u32, file: *available_images.Encoded, as_stored: bool, time: u64 };

    const pixel: [4]u8 = @splat(0);

    pub fn init(allocator: Allocator) Held {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *Held) void {
        self.clear();
        self.files.deinit(self.allocator);
        self.fonts.deinit(self.allocator);
        self.* = undefined;
    }

    /// For a list that is begun again.
    pub fn clear(self: *Held) void {
        for (self.files.items) |*one| one.file.release();
        dropping.all(&self.files);
        for (self.fonts.keys()) |font| font.release();
        dropping.all(&self.fonts);
    }

    fn add(self: *Held, file: *const available_images.Encoded, as_stored: bool, to: *dl.Builder) error{ OutOfMemory, TooLarge }!u32 {
        try self.files.ensureUnusedCapacity(self.allocator, 1);
        const image = try to.picture(.{ .width = 1, .height = 1, .pixels = &pixel });
        self.files.appendAssumeCapacity(.{ .image = image, .file = @constCast(file).retain(), .as_stored = as_stored, .time = file.playedFor() });
        return image;
    }

    pub fn holdFont(self: *Held, font: *font_loading.LoadedFont) Allocator.Error!void {
        const entry = try self.fonts.getOrPut(self.allocator, font);
        if (!entry.found_existing) _ = font.retain();
    }
};

/// What the making of one picture has: from its beginning to its end, and as long as its list is there.
pub const Picturing = struct {
    /// What the list has slices of - the pixels of pictures - and what stands as long.
    keep: Allocator,
    /// Whom a drawing asks how wide its letters are.
    drawing_host: *const svg_geometry.Host,
    /// Who lays out the drawings that have HTML in them; null: nobody, and it is not seen.
    browser: ?*platform.BrowserPlatform = null,
    /// The document that a frame shows; null for none.
    documentIn: *const fn (container: *Instance) ?*Instance,
    /// The document that the picture is of, and what the canvas of it is: null where it is what whoever wants the picture has under it (`pageCanvas`).
    document: ?*Instance = null,
    canvas: ?dl.Color = null,
    /// How deep the page that is being painted is in others.
    depth: u32 = 0,
    /// The pictures that are in the list already.
    images: std.AutoHashMapUnmanaged(*const anyopaque, ?u32) = .empty,
    /// The files that are drawings, read.
    drawings: std.AutoArrayHashMapUnmanaged(Shown, *DrawingFile) = .empty,
    /// The ones that are as they are in their files, and whether those are asked for now: `image-orientation: none` (CSS Images 3 5.1).
    stored: std.AutoHashMapUnmanaged(*const anyopaque, ?u32) = .empty,
    as_stored: bool = false,
    /// The used color scheme of the box that is painted: what a drawing in it is shown on.
    is_dark: bool = false,
    /// Those that a style names with an element of them, which is no mask: each is a picture as well.
    // tombstones: short-lived - one picture's, in its arena.
    named: std.AutoHashMapUnmanaged(*const svg_resources.Resource, *DrawingFile) = .empty,
    waits: bool = false,
    /// The canvases whose pictures' files are to be read before anybody can have their pixels (`waitForCanvas`).
    canvases: std.ArrayList(*Instance) = .empty,
    /// It is between two rounds, where a document can be made.
    is_reading: bool = false,
    /// The list is kept longer than this: what that needs goes here.
    held: ?*Held = null,
    /// In the middle of a layout no drawing is read as a document: each is the picture that a decoder makes of it (float_shapes.zig).
    only_pixels: bool = false,
    /// The pictures that files bring with them, by the element that has each, or by the address in the style: held.
    brought: std.AutoHashMapUnmanaged(*const anyopaque, ?*available_images.Image) = .empty,
    /// The texts of each document's list items.
    counted: std.AutoHashMapUnmanaged(*Instance, ?*generated_text.GeneratedText) = .empty,
    /// What is highlighted in each document.
    highlighted: std.AutoHashMapUnmanaged(*Instance, highlight_paint.Highlights) = .empty,
    lines: std.ArrayList(platform.TextLine) = .empty,
    shadows: std.ArrayList(platform.TextShadow) = .empty,
    /// What it shows as visited; null where it is of no page (an image): nothing.
    seen: ?visited_links.Seen = null,
    /// Of a page that is printed: what else is said of it.
    marks: ?*print_marks.Marks = null,

    /// Lets go of the documents that it read.
    pub fn deinit(self: *Picturing) void {
        if (self.seen) |*seen| seen.forget();
        for (self.drawings.values()) |file| {
            if (platform.capabilities.layout != .unsupported) if (file.page_size != null) if (self.browser) |browser| if (file.document.get()) |document| platform.discardLayout(browser, layout_source.nodeId(document));
            file.document.release();
        }
        var named = self.named.valueIterator();
        while (named.next()) |file| file.*.document.release();
        var pictures = self.brought.valueIterator();
        while (pictures.next()) |picture| if (picture.*) |own| own.release();
        var it = self.counted.valueIterator();
        while (it.next()) |texts| if (texts.*) |own| own.destroy();
    }

    /// A file, and by which fragment of its URL (svg_view.zig).
    const Shown = struct { file: *const available_images.Encoded, fragment: u64 };

    /// `file`, a drawing, read for a page of `owner`'s, which names it by `url`; null where it is none.
    pub fn drawingFile(self: *Picturing, file: *const available_images.Encoded, url: []const u8, owner: *Instance) error{ OutOfMemory, TooLarge }!?*const DrawingFile {
        const fragment = url[std.mem.indexOfScalar(u8, url, '#') orelse url.len ..];
        const entry = try self.drawings.getOrPut(self.keep, .{ .file = file, .fragment = std.hash.Wyhash.hash(0, fragment) });
        if (!entry.found_existing) {
            errdefer _ = self.drawings.pop();
            const own = try self.keep.create(DrawingFile);
            own.* = .{ .file = file, .url = try std.mem.concat(self.keep, u8, &.{ "about:blank", fragment }), .owner = owner };
            entry.value_ptr.* = own;
            // (While styles are read no document can be made: `readDrawings`.)
            self.waits = true;
        }
        return if (entry.value_ptr.*.document.get() != null) entry.value_ptr.* else null;
    }

    /// `resource`, a document that a style of `owner`'s page names an element of by `url`, as a picture; null before the next round (`readDrawings`). (APPROXIMATION: a page that names several elements of it so has
    /// the first one of them as its target in all.)
    fn namedFile(self: *Picturing, resource: *const svg_resources.Resource, url: []const u8, owner: *Instance) error{OutOfMemory}!?*const DrawingFile {
        const entry = try self.named.getOrPut(self.keep, resource);
        if (!entry.found_existing) {
            errdefer _ = self.named.remove(resource);
            const own = try self.keep.create(DrawingFile);
            own.* = .{ .file = null, .url = try self.keep.dupe(u8, url), .owner = owner };
            own.document.set(resource.parsed.get());
            entry.value_ptr.* = own;
            self.waits = true;
        }
        return if (entry.value_ptr.*.is_read) entry.value_ptr.* else null;
    }

    /// Whether nothing of `element`, a canvas, can be seen before the next round: an SVG picture was drawn on it, whose file nobody has read (dom/kept_drawing.zig).
    fn waitForCanvas(self: *Picturing, element: *Instance) error{OutOfMemory}!bool {
        const bitmap = image_sources.canvasBitmap(element) orelse return false;
        if (!bitmap.drawing.waitsForFiles()) return false;
        try self.canvases.append(self.keep, element);
        self.waits = true;
        return true;
    }

    /// The picture in the `data:` address of `element`, an image element of a drawing that is a file, or whose picture is not there yet. BORROWED.
    pub fn broughtBy(self: *Picturing, element: *Instance) error{OutOfMemory}!?*const available_images.Image {
        const entry = try self.brought.getOrPut(self.keep, element);
        if (!entry.found_existing) {
            entry.value_ptr.* = null;
            if (svg_resources.href(element)) |address| entry.value_ptr.* = available_images.ofData(element.ctx.allocator, address);
        }
        return entry.value_ptr.*;
    }

    /// Reads the files that were asked for, between two rounds: whether there was one, and another round has more to show.
    pub fn readDrawings(self: *Picturing) bool {
        if (!self.waits) return false;
        self.waits = false;
        self.is_reading = true;
        defer self.is_reading = false;
        for (self.canvases.items) |element| if (image_sources.canvasBitmap(element)) |bitmap| bitmap.drawing.readFiles();
        dropping.all(&self.canvases);
        for (self.drawings.values()) |file| if (!file.is_read) {
            file.is_read = true;
            engine.runInRealm(file.owner.ctx, DrawingFile.read, file) catch {};
        };
        var named = self.named.valueIterator();
        while (named.next()) |file| if (!file.*.is_read) {
            file.*.is_read = true;
            engine.runInRealm(file.*.owner.ctx, DrawingFile.target, file.*) catch {};
        };
        dropping.all(&self.images);
        dropping.all(&self.stored);
        return true;
    }

    /// The text of the marker whose number is `id` (dom.layout_source.idOf), that of a list item which stands outside of it: the layout has no use for it, and it is counted for the picture
    /// alone. BORROWED.
    pub fn markerText(self: *Picturing, document: *Instance, id: u64) []const u8 {
        const entry = self.counted.getOrPut(self.keep, document) catch return "";
        if (!entry.found_existing) entry.value_ptr.* = generated_text.read(document.ctx.allocator, document) catch null;
        return (entry.value_ptr.* orelse return "").textOf(id);
    }

    pub const DrawingFile = struct {
        /// Null: somebody else read it.
        file: ?*const available_images.Encoded,
        /// What its document has for a URL: what of it is shown, and no more, for it loads nothing.
        url: []const u8 = "about:blank",
        owner: *Instance,
        is_read: bool = false,
        document: node_holds.RefHold = .{},
        /// Of one with a foreignObject, whose HTML has a layout: how large it is laid out, as a page that is a drawing.
        page_size: ?platform.Size = null,

        /// Its svg element; null for a file of something else.
        fn root(self: *const DrawingFile) ?*NodeBase {
            const document = self.document.get() orelse return null;
            const first = (bridge.getNodeBase(document) orelse return null).firstElementChild() orelse return null;
            const data = element_data.ofNode(first) orelse return null;
            return if (data.name.is(.svg, "svg")) first else null;
        }

        fn read(context: ?*anyopaque) void {
            const self: *DrawingFile = @ptrCast(@alignCast(context.?));
            _ = svg_resources.parseDocument(self.owner.ctx.allocator, self.owner, self.owner.ctx, self.file.?.bytes, self.file.?.mime, self.url, &self.document) catch {};
            // (No task of this document ever runs.)
            const document = self.document.get() orelse return;
            @import("svg_use_shadow.zig").buildNow(document);
            target(context);
            defer self.asPage(document) catch {};
            if (@import("style/engine.zig").hasFontRules(document)) if (@import("interfaces").Document.get_fonts(document)) |fonts| {
                if (@import("style/hooks.zig").fontSetOf(fonts)) |set| set.takeBrought() catch {};
            } else |_| {};
        }

        /// A drawing with a foreignObject is laid out as a page. (SVG 2 2.6.4: it "must behave as if" nothing but `data:` addresses could be loaded, so its images are those that it brings.)
        fn asPage(self: *DrawingFile, document: *Instance) !void {
            const node = bridge.getNodeBase(document) orelse return;
            if (platform.capabilities.layout == .unsupported or !node.documentBits().foreign_objects_seen) return;
            const natural = layout_source.drawingsSize((self.root() orelse return).instance());
            // (One that says no size is laid out in the default object size, CSS Images 3 5.1, and drawn as large as its place.)
            const width = if (natural.has_width) natural.width else if (natural.has_height and natural.ratio > 0) natural.height * natural.ratio else 300;
            const height = if (natural.has_height) natural.height else if (natural.ratio > 0) width / natural.ratio else 150;
            if (!(width > 0 and height > 0)) return;
            try style_engine.setPicture(document, .{ .width = width, .height = height }, documentOf(self.owner) orelse self.owner);
            _ = refcount.watchLayout(document);
            var at = descendant_elements.elementAfter(node, node);
            while (at) |element| : (at = descendant_elements.elementAfter(element, node)) {
                const data = element_data.ofNode(element) orelse continue;
                if (!data.name.is(.html, "img")) continue;
                const address = try document.ctx.allocator.dupe(u8, attributeOf(data, "src"));
                defer document.ctx.allocator.free(address);
                if (std.ascii.startsWithIgnoreCase(address, "data:")) try interfaces.HTMLImageElement.set_src(element.instance(), address);
            }
            self.page_size = .{ .width = width, .height = height };
        }

        /// HTML 7.4.6.3: the element that the fragment of the picture's URL names is this document's target (`:target`), where nobody navigates to it.
        fn target(context: ?*anyopaque) void {
            const self: *DrawingFile = @ptrCast(@alignCast(context.?));
            const document = self.document.get() orelse return;
            const base = self.root() orelse return;
            const mark = std.mem.indexOfScalar(u8, self.url, '#') orelse return;
            if (self.url.len == mark + 1) return;
            const fragment = self.owner.ctx.allocator.dupe(u8, self.url[mark + 1 ..]) catch return;
            defer self.owner.ctx.allocator.free(fragment);
            const its = svg_fragments.elementById(base, fragment) orelse svg_fragments.elementById(base, std.Uri.percentDecodeInPlace(fragment)) orelse return;
            @import("target_element.zig").set(document, its.registeredInstance());
        }
    };

    fn image(self: *Picturing, of: *const anyopaque, source: *const image_sources.ImageSource, to: *dl.Builder) Error!?u32 {
        const entry = try self.images.getOrPut(self.keep, of);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        const size = @as(usize, source.width) * source.height * 4;
        if (size == 0 or source.pixels.len < size) return null;
        // (They are lent for this call alone.)
        const own = try self.keep.dupe(u8, source.pixels[0..size]);
        if (canvas_colors.Converter.init(source.space, .srgb)) |found| {
            var converter = found;
            converter.all(image_sources.asPixels(own), source.alpha);
        }
        entry.value_ptr.* = try listed(source.width, source.height, own, source.alpha == .premultiplied, to);
        return entry.value_ptr.*;
    }

    /// `file` where `at` is, as large as that, its letters by `writer`.
    pub fn drawFile(self: *Picturing, file: *const DrawingFile, allocator: Allocator, scratch: Allocator, writer: ?*const platform.LetterWriter, to: *dl.Builder, at: dl.Rect) box_picture.Error!void {
        const root = file.root() orelse return;
        // 8.6: "A value of zero disables rendering of the element."
        if (svg_reflection.text(root.instance(), "viewBox", .animated)) |given| if (svg_values.parseViewBox(given)) |box| if (box.width == 0 or box.height == 0) return;
        if (file.page_size) |size| if (self.browser) |browser| if (file.document.get()) |document| {
            if (self.depth == 64) return;
            self.depth += 1;
            defer self.depth -= 1;
            try to.add(.clip_rect, .{ .shape = .{ .rect = at } });
            try to.add(.transform, .{ .a = number(at.width / size.width), .b = 0, .c = 0, .d = number(at.height / size.height), .e = at.x, .f = at.y });
            try listOf(browser, document, .{ .width = size.width, .height = size.height }, to);
            try to.pop();
            return to.pop();
        };
        const as_stored = self.as_stored;
        self.as_stored = false;
        defer self.as_stored = as_stored;
        // (A document that several pictures name a part of is no picture of a size.)
        if (file.file != null) style_engine.setDrawing(file.document.get() orelse return, .{ .width = at.width, .height = at.height }, self.is_dark, documentOf(file.owner) orelse file.owner) catch return error.OutOfMemory;
        const its = (svg_geometry.Drawing.beginFile(allocator, root, .{ at.width, at.height }, file.file != null, self.drawing_host) catch return error.OutOfMemory) orelse return;
        defer its.end();
        try to.add(.clip_rect, .{ .shape = .{ .rect = at } });
        // (Such a file loads nothing, SVG 2 2.6.4: its pictures are those that it brings, `broughtBy`.)
        var painter: svg_picture.Painter = .{ .drawing = its, .to = to, .scratch = scratch, .writer = writer, .picturing = self };
        // The svg element is a box, whose background is the picture's (SVG 2 2.1, "the outermost svg element"), and what that is seen through is all of it.
        var opened: u32 = 2;
        if (its.styleOf(root) catch null) |held| {
            defer held.release();
            opened += painter.groupOfFile(held.style, at) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
            const it: box_picture.Asked = .{ .style = held.style, .box = .of(at), .to = to, .scratch = scratch };
            try it.ownBackground();
        }
        try to.add(.transform, .translation(at.x, at.y));
        painter.paint() catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
        for (0..opened) |_| try to.pop();
    }

    /// The picture that `url` names in a style of `node`, added to `to`; null: it is not there, or is none.
    pub fn pictureAt(self: *Picturing, node: *Instance, url: *const css.style_values.ResourceUrl, to: *dl.Builder) box_picture.Error!?box_picture.Picture {
        const document = documentOf(node) orelse return null;
        const its = resource_loading.pictureOf(document, url.*) orelse {
            if (self.only_pixels) return null;
            if (resource_loading.documentOf(document, url)) |named| return drawn(try self.namedFile(named, url.url, document) orelse return null);
            // A document that no window shows loads nothing, and has the pictures that it brings.
            if (!std.ascii.startsWithIgnoreCase(url.url, "data:") or (interfaces.Document.get_defaultView(document) catch null) != null) return null;
            const brought = try self.brought.getOrPut(self.keep, url.url.ptr);
            if (!brought.found_existing) brought.value_ptr.* = available_images.ofData(document.ctx.allocator, url.url);
            const own = brought.value_ptr.* orelse return null;
            return self.pictureFrom(&.{ .size = own.sizeOf(), .encoded = @constCast(own.encoded orelse return null) }, url.url, document, to);
        };
        return self.pictureFrom(&its, url.url, document, to);
    }

    /// The picture `image` that `element` of a drawing in `document` names.
    pub fn imageOf(self: *Picturing, element: *Instance, image_: *const available_images.Image, document: *Instance, to: *dl.Builder) Error!?box_picture.Picture {
        const encoded = image_.encoded orelse return null;
        return self.pictureFrom(&.{ .size = image_.sizeOf(), .encoded = @constCast(encoded) }, svg_resources.href(element) orelse "", document, to);
    }

    /// The picture that an feImage of `document` brings with it, or that its document has asked for; null for one of an element, and where it is not there.
    pub fn referencedAt(self: *Picturing, element: *Instance, document: *Instance, to: *dl.Builder) Error!?box_picture.Picture {
        if (try self.broughtBy(element)) |own| return self.imageOf(element, own, document, to);
        return self.pictureFrom(&(try resource_loading.referencedImage(element) orelse return null), svg_resources.href(element) orelse "", document, to);
    }

    fn pictureFrom(self: *Picturing, its: *const resource_loading.Fetched, url: []const u8, document: *Instance, to: *dl.Builder) error{ OutOfMemory, TooLarge }!?box_picture.Picture {
        const size = &its.size.metadata;
        if (its.size.vector and !self.only_pixels) {
            return drawn(try self.drawingFile(its.encoded, url, document) orelse return null);
        }
        const number_of_it = try self.decoded(its.encoded, to) orelse return null;
        const across, const down = self.standing(.{ size.width, size.height }, size.is_sideways);
        var width, var height = its.size.seen();
        if (self.as_stored and size.is_sideways) std.mem.swap(f64, &width, &height);
        return .{ .width = width, .height = height, .ratio = if (height > 0) width / height else null, .what = .{ .pixels = .{ .image = number_of_it, .width = across, .height = down } } };
    }

    /// A picture that is a drawing, as large as its root says (SVG 2 7.12), which the image that a script reads has rounded and filled up.
    fn drawn(file: *const DrawingFile) ?box_picture.Picture {
        const root = file.root() orelse return null;
        const natural = layout_source.drawingsSize(root.registeredInstance() orelse return null);
        return .{ .width = if (natural.has_width) natural.width else null, .height = if (natural.has_height) natural.height else null, .ratio = if (natural.ratio > 0) natural.ratio else null, .what = .{ .drawing = file } };
    }

    /// How large `picture` is for one who shows it in a place as large as `area`, by a `preserveAspectRatio` (SVG 2 8.6): one without a size of its own is as large as that, or as its ratio has it there.
    pub fn sizeFor(picture: *const box_picture.Picture, area: [2]f64) [2]f64 {
        if (picture.width) |width| if (picture.height) |height| return .{ width, height };
        return if (picture.ratio) |ratio| .{ ratio * area[1], area[1] } else area;
    }

    /// `size`, a picture's as its file has it turned, for who shows it now.
    fn standing(self: *const Picturing, size: [2]u32, is_sideways: bool) [2]u32 {
        return if (self.as_stored and is_sideways) .{ size[1], size[0] } else size;
    }

    fn naturalOf(self: *const Picturing, natural: platform.NaturalSize) box_picture.Natural {
        const swaps = self.as_stored and natural.is_sideways;
        return .{
            .width = if (natural.has_width) (if (swaps) natural.height else natural.width) else null,
            .height = if (natural.has_height) (if (swaps) natural.width else natural.height) else null,
            .ratio = if (natural.ratio > 0) natural.ratio else null,
        };
    }

    /// The image of a file, decoded.
    pub fn decoded(self: *Picturing, file: *const available_images.Encoded, to: *dl.Builder) error{ OutOfMemory, TooLarge }!?u32 {
        const entry = try (if (self.as_stored) &self.stored else &self.images).getOrPut(self.keep, file);
        if (entry.found_existing) return entry.value_ptr.*;
        entry.value_ptr.* = null;
        if (self.held) |held| {
            entry.value_ptr.* = try held.add(file, self.as_stored, to);
            return entry.value_ptr.*;
        }
        // ("For animated raster image formats (...), the first frame of the animation sequence is used", CSS Shapes 1 4. Chrome 159 has that; Firefox 162 and Safari 27.3 the one that is seen as the lines
        // are laid out.)
        const its = (if (self.only_pixels) file.decodeFirst(self.keep, self.as_stored) else file.decodeNow(self.keep, self.as_stored)) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        entry.value_ptr.* = try decodedTo(&its, to);
        return entry.value_ptr.*;
    }

    fn decodedTo(its: *const platform.DecodedImage, to: *dl.Builder) error{ OutOfMemory, TooLarge }!?u32 {
        const pixels = @constCast(its.pixels.slice());
        if (pixels.len == 0 or pixels.len < @as(usize, its.width) * its.height * 4) return null;
        return try listed(its.width, its.height, pixels, false, to);
    }

    /// All that `list` draws, where `held` has what is missing in it.
    pub fn insert(self: *Picturing, list: *const dl.List, held: *const Held, scratch: Allocator, to: *dl.Builder) error{ OutOfMemory, TooLarge }!void {
        const others = try scratch.alloc(dl.Builder.Other, held.files.items.len);
        for (others, held.files.items) |*other, *one| {
            // (Its own address stands for it: the same file may be there as it is now.)
            const entry = try self.images.getOrPut(self.keep, one);
            if (!entry.found_existing) {
                entry.value_ptr.* = null;
                if (one.file.decodeAt(self.keep, one.as_stored, one.time)) |its| {
                    entry.value_ptr.* = try decodedTo(&its, to);
                } else |err| if (err == error.OutOfMemory) return error.OutOfMemory;
            }
            other.* = .{ .image = one.image, .by = entry.value_ptr.* };
        }
        try to.insert(list, others);
    }

    /// Its number in the list, which has `pixels` from here on.
    fn listed(width: u32, height: u32, pixels: []u8, premultiplied: bool, to: *dl.Builder) error{ OutOfMemory, TooLarge }!u32 {
        var is_opaque = true;
        const size = @as(usize, width) * height * 4;
        var at: usize = 0;
        while (at < size) : (at += 4) {
            const alpha = pixels[at + 3];
            if (alpha == 255) continue;
            is_opaque = false;
            if (premultiplied) for (pixels[at..][0..3]) |*part| {
                part.* = image_sources.unpremultiply(part.*, alpha);
            };
        }
        return to.picture(.{ .width = width, .height = height, .pixels = pixels, .is_opaque = is_opaque });
    }
};

/// The old or the new image of a captured element.
pub const Captured = struct { of: *const view_transitions.Captured, part: view_transitions.Part };

/// Whose box it is, and what is asked of it.
pub const Asked = struct {
    source: *Source,
    picturing: *Picturing,
    node: *Instance,
    /// Null: the element's own.
    pseudo: ?[]const u8,
    what: *const platform.BoxToPaint,
    to: *dl.Builder,
    /// Goes with the answer.
    scratch: Allocator,
    /// Of `::view-transition-old` and `-new`: whose image it is.
    image: ?Captured = null,
    /// How many px of `what`, which are the page's, one of the style's own is (layout_source.zig `zoomOf`).
    zoom: f64 = 1,

    /// Whether the background of a box of `style` is wanted: on paper not each is, "to limit ink usage" (CSS Color Adjustment 1 3).
    fn prints(self: *const Asked, style: *const ComputedStyle) bool {
        const marks = self.picturing.marks orelse return true;
        return marks.has_backgrounds or style.keyword(.print_color_adjust) == .exact;
    }

    fn styled(self: *const Asked, style: *const ComputedStyle) box_picture.Asked {
        const what = self.what;
        var box: box_picture.Box = .of(rectOf(what.box));
        box.borders = what.border;
        box.paddings = what.padding;
        box.whole = rectOf(what.whole);
        box.is_cut = if (what.on_lines) .{ false, !what.ends, false, !what.begins } else .{ !what.begins, false, !what.ends, false };
        box.window = rectOf(what.viewport);
        if (what.scrolled.width > 0) box.scrolled = rectOf(what.scrolled);
        if (what.cells.width > 0) box.cells = rectOf(what.cells);
        return .{ .style = style, .box = box, .to = self.to, .scratch = self.scratch, .gap = rectOf(what.gap), .has_edges = what.has_edges, .shadow_apart = what.shadow_apart, .zoom = number(self.zoom), .pictures = .{ .context = @constCast(self), .find = findPicture, .draw = drawPicture, .choose = chooseImage }, .filters = .{ .context = self, .find = findFilter }, .masks = .{ .context = self, .find = findMask, .draw = drawMask } };
    }

    fn chooseImage(context: ?*anyopaque, set: *const css.image_values.Set) ?*const css.image_values.Candidate {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        return resource_loading.chosenOf(documentOf(self.node) orelse return null, set);
    }

    fn findPicture(context: ?*anyopaque, url: *const css.style_values.ResourceUrl, to: *dl.Builder) box_picture.Error!?box_picture.Picture {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        return self.picturing.pictureAt(self.node, url, to);
    }

    /// What a `filter` element that the box's style names does to it: in coordinates that begin in the corner of its border box, as in Chrome, Firefox and Safari.
    fn findFilter(context: ?*const anyopaque, reference: *const css.style_values.Value, is_tainted: bool, to: *dl.Builder) box_picture.Error!?dl.Filter {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        const node = bridge.getNodeBase(self.node) orelse return null;
        const filter = svg_geometry.Drawing.referenced(node, reference.*, .filter) orelse return null;
        const box = self.what.box;
        return svg_filter.make(&.{
            .styles = .{ .source = self.source },
            .box = .{ .x = box.x, .y = box.y, .width = box.width, .height = box.height },
            .origin = .{ box.x, box.y },
            .viewport = .{ box.width, box.height },
            .to = to,
            .scratch = self.scratch,
            .picturing = self.picturing,
            .writer = self.what.letters,
            .elements = .{ .context = self, .draw = drawElement },
            .source_is_tainted = is_tainted,
        }, filter) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
    }

    /// svg_filter.zig `Elements`.
    fn drawElement(context: *const anyopaque, element: *NodeBase, to: *dl.Builder) Error!void {
        const self: *const Asked = @ptrCast(@alignCast(context));
        var of: Referenced = .{ .asked = self };
        defer of.end();
        if (!try of.begin(element)) return;
        of.painter.to = to;
        of.painter.corner = .{ 0, 0 };
        return of.painter.alone(element);
    }

    fn findMask(context: ?*const anyopaque, url: *const css.style_values.ResourceUrl) ?box_picture.Masks.Mask {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        return svg_picture.Painter.maskOf(bridge.getNodeBase(self.node) orelse return null, url);
    }

    /// What is in a `mask` element, for this box: its lengths are of the border box, as in Chrome, Firefox and Safari, whatever `mask-origin` says.
    fn drawMask(context: ?*const anyopaque, element: *const anyopaque, to: *dl.Builder) box_picture.Error!void {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        return self.drawMaskAt(@ptrCast(@alignCast(@constCast(element))), to) catch |err| return if (err == error.TooLarge) error.TooLarge else error.OutOfMemory;
    }

    fn drawMaskAt(self: *const Asked, mask: *NodeBase, to: *dl.Builder) Error!void {
        var of: Referenced = .{ .asked = self };
        defer of.end();
        if (!try of.begin(mask)) return;
        const painter = &of.painter;
        try to.add(.transform, .translation(number(painter.corner[0]), number(painter.corner[1])));
        painter.corner = .{ 0, 0 };
        try painter.maskContents(mask, of.box, of.viewport);
        try to.pop();
    }

    /// A drawing as an image, as large as `at` (SVG 2 2.6.4): a page of its own, which shows nothing beyond that.
    fn drawPicture(context: ?*anyopaque, of: *const anyopaque, to: *dl.Builder, at: dl.Rect) box_picture.Error!void {
        const self: *const Asked = @ptrCast(@alignCast(context.?));
        if (self.image) |*image| if (of == @as(*const anyopaque, image)) return self.drawCaptured(image, to, at);
        return self.picturing.drawFile(@ptrCast(@alignCast(of)), self.source.allocator, self.scratch, self.what.letters, to, at);
    }

    /// The image of a captured element where `at` is (CSS View Transitions 1 7.7): the old one from the list that was made then, and the new one as the element is now. What reaches out of its border
    /// box is seen all the same.
    fn drawCaptured(self: *const Asked, image: *const Captured, to: *dl.Builder, at: dl.Rect) box_picture.Error!void {
        const box = image.of.imageBox(image.part);
        if (!(box.width > 0 and box.height > 0)) return;
        try to.add(.transform, .{ .a = number(at.width / box.width), .b = 0, .c = 0, .d = number(at.height / box.height), .e = at.x, .f = at.y });
        const element = if (image.part == .old) null else image.of.newElement();
        // 1. Of the document element it is "the region of document (including its canvas background and any top layer content) that intersects the snapshot containing block". That canvas is opaque in
        // the page of a tab, and what is under the picture is not seen through it; the one of a document in an iframe is not (`pageCanvas`).
        // (APPROXIMATION: it is for a screenshot too that asks for nothing under the page.)
        const is_page = if (element) |own| isRootElement(own) else image.of.old_is_root;
        if (is_page) {
            const all: dl.Rect = .{ .x = 0, .y = 0, .width = number(box.width), .height = number(box.height) };
            try to.add(.clip_rect, .{ .shape = .{ .rect = all } });
            if (documentOf(self.node) == self.picturing.document) try to.add(.fill_rect, .{ .rect = all, .paint = .of((try self.canvasUnder(image, element)) orelse .white) });
        }
        if (image.part == .old) {
            if (image.of.old_picture) |*picture| try picture.draw(self.picturing, self.scratch, to);
        } else if (element) |own| if (self.picturing.browser) |browser| if (documentOf(own)) |document| {
            _ = platform.elementList(browser, layout_source.nodeId(document), layout_source.nodeId(own), to) catch return error.OutOfMemory;
        };
        if (is_page) try to.pop();
        try to.pop();
    }

    /// The color that the canvas of the page has without a background (`pageCanvas`) in `image`, whose `element` is the document element now.
    fn canvasUnder(self: *const Asked, image: *const Captured, element: ?*Instance) Error!?dl.Color {
        const root = element orelse return if (image.of.old_picture) |*picture| picture.its.canvas else null;
        const held = (try self.source.readStyleOf(root, null)) orelse return null;
        defer held.release();
        return pageCanvas(held.style);
    }
};

/// How many commands are open (`LayoutSource.paint`).
///
/// A box that is zoomed is painted as if it were not, under a scale; what stays open is under the one that takes that back, for what comes in it is in px of the page.
pub fn paint(asked: *const Asked, style: *const ComputedStyle) Error!u32 {
    if (asked.zoom == 1 or asked.what.part == .has_outline or asked.what.part == .look or asked.what.part == .link or asked.what.part == .reach) return paintBox(asked, style);
    const by = 1 / asked.zoom;
    var what = asked.what.*;
    for ([_]*platform.Rect{ &what.box, &what.whole, &what.viewport, &what.scrolled, &what.gap, &what.cells }) |rect| rect.* = .{ .x = rect.x * by, .y = rect.y * by, .width = rect.width * by, .height = rect.height * by };
    for (&what.border, &what.padding, &what.margin) |*border, *padding, *margin| {
        border.* *= by;
        padding.* *= by;
        margin.* *= by;
    }
    var own = asked.*;
    own.what = &what;
    const to = asked.to;
    try to.add(.transform, .scaling(number(asked.zoom), number(asked.zoom)));
    const opened = try paintBox(&own, style);
    if (opened == 0) {
        try to.pop();
        return 0;
    }
    try to.add(.transform, .scaling(number(by), number(by)));
    return opened + 2;
}

fn paintBox(asked: *const Asked, style: *const ComputedStyle) Error!u32 {
    const before = .{ asked.picturing.as_stored, asked.picturing.is_dark };
    asked.picturing.as_stored, asked.picturing.is_dark = .{ style.keyword(.image_orientation) == .none, style.flags.used_color_scheme == .dark };
    defer asked.picturing.as_stored, asked.picturing.is_dark = before;
    var it = asked.styled(style);
    const control = if (asked.pseudo == null) control_paint.kindOf(asked.node) else null;
    if (control != null) {
        it.is_native = control_paint.isNative(asked.node, style, control.?);
        it.is_disabled = it.is_native and control_paint.isDisabled(asked.node);
    }
    const is_marker = if (asked.pseudo) |name| std.mem.endsWith(u8, name, "marker") else false;
    switch (asked.what.part) {
        .canvas => try canvas(asked, style),
        .box => {
            try it.decorations(asked.prints(style) and !(asked.pseudo == null and isOnCanvas(asked.source, asked.node, style)));
            // (A background of the page's own is seen, as the rule of the browser's sheet for a chosen option is under it in Chrome 160 and Firefox 162.)
            if (!style.flags.in_base_appearance and isChosenRow(asked) and box_picture.color.used(style, .background_color).alpha == 0) try asked.to.add(.fill_rect, .{ .rect = it.box.border, .paint = .of(.hex(if (style.flags.used_color_scheme == .dark) 0x545454 else 0xCECECE)) });
            // (One that is written, or a picture, the layout has in the box.)
            if (is_marker) try control_paint.marker(&it, true, style.keyword(.direction) == .rtl) else if (asked.pseudo != null) try filling(&it);
            // (Two sheets: the box's letters go on the second.)
            if (asked.prints(style) and try it.throughLetters()) return 2;
        },
        .shadow => try it.shadow(),
        .file_button => {
            const held = (try asked.source.readStyleOf(asked.node, "file-selector-button")) orelse return 0;
            defer held.release();
            var button = asked.styled(held.style);
            button.is_native = held.style.keyword(.appearance) != .none and !held.style.flags.has_own_look;
            button.is_disabled = control_paint.isDisabled(asked.node);
            try button.decorations(asked.prints(held.style));
        },
        .outline => try it.outline(),
        .has_outline => return @intFromBool(style.keyword(.outline_style) != .none),
        .reach => return @intFromFloat(@min(@ceil(try it.farthest(asked.pseudo != null or isOpen(asked.node)) * asked.zoom), platform.BoxToPaint.Part.anywhere)),
        .look => {
            const Part = platform.BoxToPaint.Part;
            const has_background = box_picture.color.used(style, .background_color).alpha > 0 or style.get(.background_image) != .keyword;
            const has_shadow = style.get(.box_shadow) == .box_shadow;
            var said: u32 = @as(u32, if (has_background) Part.background else 0) | @as(u32, if (has_shadow) Part.shadows else 0) | @as(u32, if (style.keyword(.empty_cells) == .hide) Part.hides else 0);
            for ([_]Longhand{ .border_top_style, .border_right_style, .border_bottom_style, .border_left_style }, 0..) |side, at| {
                const rank: u32 = switch (style.keyword(side)) {
                    .double => 8,
                    .solid => 7,
                    .dashed => 6,
                    .dotted => 5,
                    .ridge => 4,
                    .outset => 3,
                    .groove => 2,
                    .inset => 1,
                    else => 0,
                };
                said |= rank << @intCast(Part.ranks + 4 * at);
            }
            return said;
        },
        .contents => if (control) |kind| try control_paint.contents(&it, asked.node, kind) else {
            try contents(asked, style);
            if (asked.pseudo == null) try control_paint.player(&it, asked.node);
            if (asked.pseudo == null) try highlighted(asked);
        },
        .marker => try besideItem(asked, &it),
        .link => if (asked.picturing.marks) |marks| if (asked.pseudo == null) try marks.of(asked.scratch, asked.node, asked.what, asked.to, asked.picturing.depth),
        .edge => try it.side(asked.what.side),
        .rules => if (asked.what.gaps) |gaps| try rules(asked, &it, gaps),
        .group => {
            it.is_root = asked.pseudo == null and isRootElement(asked.node);
            var sheet: Referenced = .{ .asked = asked };
            defer sheet.end();
            if (try sheet.clipSheet(style)) it.cut = sheet.cut();
            const cut = try clip(asked, style);
            return cut + try it.group();
        },
        .group_end => {
            var sheet: Referenced = .{ .asked = asked };
            defer sheet.end();
            if (try sheet.clipSheet(style)) it.cut = sheet.cut();
            if (asked.what.in_pieces) return it.endGroupOfPieces();
            try it.endGroup();
        },
        .mask => try it.maskPiece(),
    }
    return 0;
}

/// The gaps as the picture of a box has them, in px of its style.
fn rules(asked: *const Asked, it: *const box_picture.Asked, gaps: *const platform.GapLines) Error!void {
    const Gap = box_picture.gap_rules.Gap;
    const by = 1 / asked.zoom;
    const all = try asked.scratch.alloc(Gap, gaps.count);
    for (all, gaps.lines[0..gaps.count]) |*to, *line| {
        const parts = try asked.scratch.alloc(Gap.Part, line.part_count);
        for (parts, gaps.parts[line.first_part..][0..line.part_count]) |*part, *own| {
            part.* = .{ .from = own.from * by, .to = own.to * by, .is_covered = own.is_covered, .has_near = own.has_near, .has_far = own.has_far, .is_flanked = own.is_flanked };
        }
        to.* = .{
            .is_column = line.is_column,
            .is_upright = line.is_upright,
            .is_grid_axis = line.is_grid_axis,
            .index = line.index,
            .count = line.count,
            .across = .{ line.across[0] * by, line.across[1] * by },
            .before = .{ line.before[0] * by, line.before[1] * by },
            .behind = .{ line.behind[0] * by, line.behind[1] * by },
            .parts = parts,
        };
    }
    return it.rules(switch (gaps.kind) {
        .grid => .grid,
        .flex => .flex,
        .lanes => .lanes,
        .columns => .columns,
    }, all);
}

/// Whether the box is an option's that is chosen in a list box, which its style does not say (HTML 15.5.16). (With `appearance: base-select` its ::checkmark does.)
fn isChosenRow(asked: *const Asked) bool {
    if (asked.pseudo != null) return false;
    const data = element_data.of(asked.node) orelse return false;
    if (!data.name.is(.html, "option")) return false;
    return html_pseudo_classes.matches(asked.node, .checked);
}

/// The marker of a list item that is no text and stands beside it.
fn besideItem(asked: *const Asked, it: *const box_picture.Asked) Error!void {
    // Pictures that its own `content` has: beside the item without a gap, as a text there is.
    //
    // APPROXIMATION: a marker of pictures and of text shows its text alone.
    const written = it.style.get(.content);
    if (written == .content) {
        const content = written.content;
        const items = if (content.alternate) |alternate| content.items[0..alternate] else content.items;
        const em = try box_picture.lengths.of(asked.scratch, it.style.get(.font_size), 0) orelse 16;
        const goes_left = asked.what.side == 1;
        var x = it.box.border.x;
        for (0..items.len) |i| {
            const image = try pictureIn(asked, it, &items[items.len - 1 - i]) orelse continue;
            const natural = image.natural();
            const wide: f32 = @floatCast(natural.width orelse em);
            const high: f32 = @floatCast(natural.height orelse em);
            if (!goes_left) x -= wide;
            try image.draw(it, .of(x, it.box.whole.y - high, wide, high));
            if (goes_left) x += wide;
        }
        return;
    }
    // CSS Lists 3 3.3: "list-style-image", where that is there.
    const value = it.style.get(.list_style_image);
    if (value != .keyword) if (try box_picture.Image.of(it, value)) |image| {
        const natural = image.natural();
        const em = try box_picture.lengths.of(asked.scratch, it.style.get(.font_size), 0) orelse 16;
        const wide: f32 = @floatCast(natural.width orelse em);
        const high: f32 = @floatCast(natural.height orelse em);
        const box = it.box.border;
        // (On the baseline, and as far from the item as in Chrome and Safari.)
        const baseline = it.box.whole.y;
        const gap = 7 / it.zoom;
        const x = if (asked.what.side == 1) box.x + gap else box.x - gap - wide;
        return image.draw(it, .of(x, baseline - high, wide, high));
    };
    return control_paint.marker(it, false, asked.what.side == 1);
}

/// CSS Backgrounds 3 2.11.1: "The background of the root element becomes the background of the canvas", placed by the root's box.
fn canvas(asked: *const Asked, style: *const ComputedStyle) Error!void {
    var it = asked.styled(style);
    it.box.border = it.box.whole;
    const all = rectOf(asked.what.box);
    if (documentOf(asked.node) == asked.picturing.document) asked.picturing.canvas = pageCanvas(style);
    if (bodyForCanvas(asked.source, asked.node, style)) |body| {
        const held = (try asked.source.readStyleOf(body, null)) orelse return;
        defer held.release();
        if (isContained(held.style) or !asked.prints(held.style)) return;
        it.style = held.style;
        return it.canvas(all);
    }
    if (asked.prints(style)) try it.canvas(all);
}

/// Whether what stands in the box of `element` may be larger than that: an image, or what an svg element draws.
fn isOpen(element: *Instance) bool {
    const data = element_data.of(element) orelse return false;
    return data.name.is(.svg, "svg") or data.name.is(.html, "img") or data.name.is(.html, "canvas") or data.name.is(.html, "video");
}

/// What is under a page whose root has `style`: "On the root element, the element color scheme additionally must affect the surface color of the canvas" (CSS Color Adjustment 1 2.4); null where it
/// is white, or what is asked for in its place. (Chrome 160 has the system color `Canvas` there, as here; Firefox 162 and Safari 27.3 a dark gray of their own.)
fn pageCanvas(style: *const ComputedStyle) ?dl.Color {
    if (style.flags.used_color_scheme != .dark and !style.flags.forced_colors_active) return null;
    return systemColor(style, .canvas);
}

fn isRootElement(element: *Instance) bool {
    const parent = (bridge.getNodeBase(element) orelse return false).parent_node orelse return false;
    return parent.node_type == NodeBase.DOCUMENT_NODE;
}

/// Whether the background of `element` is the page's, and so is not painted in its own box.
fn isOnCanvas(source: *Source, element: *Instance, style: *const ComputedStyle) bool {
    const node = bridge.getNodeBase(element) orelse return false;
    const parent = node.parent_node orelse return false;
    if (parent.node_type == NodeBase.DOCUMENT_NODE) return true;
    // (Most elements are no body.)
    const data = element_data.ofNode(node) orelse return false;
    if (!data.name.is(.html, "body") or isContained(style)) return false;
    const above = parent.parent_node orelse return false;
    if (above.node_type != NodeBase.DOCUMENT_NODE) return false;
    const root = parent.registeredInstance() orelse return false;
    const held = (source.readStyleOf(root, null) catch return false) orelse return false;
    defer held.release();
    return bodyForCanvas(source, root, held.style) == element;
}

/// 2.11.2: the body whose background the page has, where the root, an html element, has none itself. ("... from that element's first HTML BODY or XHTML body child element.")
fn bodyForCanvas(source: *Source, root: *Instance, style: *const ComputedStyle) ?*Instance {
    if (style.get(.background_image) != .keyword or style.usedColor(.background_color).a != 0 or isContained(style)) return null;
    const node = bridge.getNodeBase(root) orelse return null;
    const data = element_data.ofNode(node) orelse return null;
    if (!data.name.is(.html, "html")) return null;
    var child = node.firstChild();
    while (child) |one| : (child = one.next_sibling) {
        const own = element_data.ofNode(one) orelse continue;
        if (own.name.is(.html, "body")) {
            const its = one.registeredInstance() orelse return null;
            const held = (source.readStyleOf(its, null) catch return its) orelse return its;
            defer held.release();
            // (Nor from one that has no box.)
            const box = held.style.display().box;
            return if (box == .none or box == .contents) null else its;
        }
    }
    return null;
}

/// 2.11.2, after CSS Contain 2: one with any containment gives nothing on, and takes nothing.
fn isContained(style: *const ComputedStyle) bool {
    const value = style.get(.contain);
    return value == .containment and (value.containment.size != .none or value.containment.layout or value.containment.style or value.containment.paint);
}

// What is in a replaced element.

fn contents(asked: *const Asked, style: *const ComputedStyle) Error!void {
    if (asked.image) |*image| {
        const box = image.of.imageBox(image.part);
        const it = asked.styled(style);
        const ratio: ?f64 = if (box.width > 0 and box.height > 0) box.width / box.height else null;
        return show(asked, &it, .{ .picture = .{ .width = box.width, .height = box.height, .ratio = ratio, .what = .{ .drawing = image } } });
    }
    if (asked.pseudo != null) return generated(asked, style);
    if (if (generated_pictures.isTakenBy(asked.node)) generated_pictures.alone(style) else null) |item| {
        const it = asked.styled(style);
        const shown: ?box_picture.Image = if (item.image) |image| try box_picture.Image.of(&it, image) else found: {
            for (item.resource_urls) |*url| if (try asked.picturing.pictureAt(asked.node, url, asked.to)) |picture| break :found .{ .picture = picture };
            break :found null;
        };
        if (shown) |image| return show(asked, &it, image);
    }
    const data = element_data.of(asked.node) orelse return;
    if (data.name.is(.svg, "svg")) return drawing(asked);
    const is_object = data.name.is(.html, "object");
    const is_embed = data.name.is(.html, "embed");
    if (is_object or is_embed or data.name.is(.html, "iframe") or data.name.is(.html, "frame")) {
        if (asked.picturing.documentIn(asked.node)) |document| {
            if (is_object or is_embed) if (try embeddedDrawing(asked, style, document)) return;
            return page(asked, style, document);
        }
        const picture = if (is_object) image_sources.embeddedPicture(asked.node, .object) else if (is_embed) image_sources.embeddedPicture(asked.node, .embed) else null;
        return filePicture(asked, style, picture orelse return, attributeOf(data, if (is_object) "data" else "src"));
    }
    if (data.name.is(.html, "video")) return filePicture(asked, style, image_sources.posterOf(asked.node) orelse return, attributeOf(data, "poster"));
    if (data.name.is(.html, "input")) return filePicture(asked, style, image_sources.buttonPicture(asked.node) orelse return missing(asked, style, image_sources.buttonInstead(asked.node)), attributeOf(data, "src"));
    const is_image = data.name.is(.html, "img");
    if (is_image) if (image_sources.imageFile(asked.node)) |shown| if (shown.is_drawing or asked.picturing.held != null or shown.encoded.isSeenOtherwise(asked.picturing.as_stored)) {
        var it = asked.styled(style);
        // (A drawing without a size has none for `object-fit` either, though the element is 300 by 150 px by it.)
        if (shown.is_drawing) return show(asked, &it, .{ .picture = Picturing.drawn(try asked.picturing.drawingFile(shown.encoded, shown.url, documentOf(asked.node) orelse return) orelse return) orelse return });
        const said = (image_sources.imageSize(asked.node) orelse return).natural();
        const natural = asked.picturing.naturalOf(said);
        const width, const height = asked.picturing.standing(shown.size, said.is_sideways);
        return show(asked, &it, .{ .picture = .{
            .width = natural.width,
            .height = natural.height,
            .ratio = natural.ratio,
            .what = .{ .pixels = .{ .image = try asked.picturing.decoded(shown.encoded, asked.to) orelse return, .width = width, .height = height } },
        } });
    };
    if (!is_image and data.name.is(.html, "canvas")) if (try asked.picturing.waitForCanvas(asked.node)) return;
    const usability: image_sources.Usability = if (is_image) image_sources.imageUsability(asked.node, .srgb, .now) else if (data.name.is(.html, "canvas")) image_sources.canvasUsability(asked.node) else return;
    if (usability != .good) return if (is_image) missing(asked, style, image_sources.imageInstead(asked.node));
    const image = try asked.picturing.image(asked.node, &usability.good, asked.to) orelse return;
    const natural: box_picture.Natural = if (is_image) natural: {
        const own = (image_sources.imageSize(asked.node) orelse return).natural();
        break :natural .{ .width = if (own.has_width) own.width else null, .height = if (own.has_height) own.height else null, .ratio = if (own.ratio > 0) own.ratio else null };
    } else .{ .width = @floatFromInt(usability.good.width), .height = @floatFromInt(usability.good.height) };
    var it = asked.styled(style);
    return show(asked, &it, .{ .picture = .{ .width = natural.width, .height = natural.height, .ratio = natural.ratio, .what = .{ .pixels = .{ .image = image, .width = usability.good.width, .height = usability.good.height } } } });
}

/// `image` is what is in the element's content box, or the part of it that `object-view-box` says.
fn show(asked: *const Asked, it: *const box_picture.Asked, image: box_picture.Image) Error!void {
    const natural = image.natural();
    const part = if (natural.width != null and natural.height != null) layout_source.viewOf(asked.node, it.style, natural.width.?, natural.height.?) else null;
    // (An `object`, an `embed` and an image button have no such rule in html.css, and nothing of theirs is seen outside of them in Chrome 160, Firefox 162 or Safari 27.3.)
    const is_free = if (element_data.of(asked.node)) |data| data.name.is(.html, "img") or data.name.is(.html, "canvas") or data.name.is(.html, "video") else false;
    return it.object(image, if (part) |own| .{ .x = @floatCast(own.x), .y = @floatCast(own.y), .width = @floatCast(own.width), .height = @floatCast(own.height) } else null, if (asked.image != null) .beyond else if (is_free) .by_style else .none);
}

fn attributeOf(data: anytype, name: []const u8) []const u8 {
    return if (data.findAttribute(null, name)) |attribute| attribute.value else "";
}

/// A picture that is kept as its file alone: the poster of a video, and what an image button shows. `url` is what the element calls it.
fn filePicture(asked: *const Asked, style: *const ComputedStyle, image: *const available_images.Image, url: []const u8) Error!void {
    const encoded = image.encoded orelse return;
    var it = asked.styled(style);
    if (image.vector) return show(asked, &it, .{ .picture = Picturing.drawn(try asked.picturing.drawingFile(encoded, url, documentOf(asked.node) orelse return) orelse return) orelse return });
    const natural = asked.picturing.naturalOf(image_sources.Picture.of(image).natural());
    const width, const height = asked.picturing.standing(.{ image.width, image.height }, image.is_sideways);
    return show(asked, &it, .{ .picture = .{
        .width = natural.width,
        .height = natural.height,
        .ratio = natural.ratio,
        .what = .{ .pixels = .{ .image = try asked.picturing.decoded(encoded, asked.to) orelse return, .width = width, .height = height } },
    } });
}

/// What stands where an element's picture is not (HTML 15.4.2).
fn missing(asked: *const Asked, style: *const ComputedStyle, instead: image_sources.Instead) Error!void {
    const it = asked.styled(style);
    const is_rtl = style.keyword(.direction) == .rtl;
    switch (instead) {
        .nothing => {},
        // (The layout has the text, and beside it a box for the sign, which is asked for here.)
        .text => try box_picture.missing.sign(&it, is_rtl),
        .sign => try box_picture.missing.box(&it, is_rtl),
    }
}

/// The image that is the shape of a float (float_shapes.zig), as large as its box.
pub fn shapeImage(asked: *const Asked, style: *const ComputedStyle) Error!void {
    const it = asked.styled(style);
    const image = try box_picture.Image.of(&it, style.get(.shape_outside)) orelse return;
    const target = rectOf(asked.what.box);
    // (The pixels that it has, and nothing between them: smoothed, a larger one would reach over its own edge. CSS Shapes 1 4 says nothing of it; so do Chrome 159 and Firefox 162, and Safari 27.3
    // has the smooth one.)
    if (image == .picture and image.picture.what == .pixels) {
        const own = image.picture.what.pixels;
        return it.to.add(.image, .{ .image = own.image, .source = .of(0, 0, @floatFromInt(own.width), @floatFromInt(own.height)), .target = target, .sampling = .nearest });
    }
    return image.draw(&it, target);
}

/// The gradient or the colour that is all of the `content` of a pseudo-element: it has no size, moves nothing (generated_pictures.zig `ofContent`), and fills the box as large as that is, in Chrome 160,
/// Firefox 162 and Safari 27.3 alike.
fn filling(it: *const box_picture.Asked) Error!void {
    const value = it.style.get(.content);
    if (value != .content) return;
    const content = value.content;
    const items = if (content.alternate) |alternate| content.items[0..alternate] else content.items;
    if (items.len != 1 or items[0].kind != .image) return;
    const image = try box_picture.Image.of(it, items[0].image orelse return) orelse return;
    if (image == .picture) return;
    const box = &it.box;
    const at: [4]f64 = .{ box.borders[3] + box.paddings[3], box.borders[0] + box.paddings[0], box.borders[1] + box.paddings[1], box.borders[2] + box.paddings[2] };
    const rect: platform.Rect = .{ .x = box.border.x + at[0], .y = box.border.y + at[1], .width = box.border.width - at[0] - at[2], .height = box.border.height - at[1] - at[3] };
    if (rect.width > 0 and rect.height > 0) try image.draw(it, rectOf(rect));
}

/// One of the pictures in what a pseudo-element's `content` has, or a marker's (dom.layout_source `picturesIn`, which counts them so).
fn generated(asked: *const Asked, style: *const ComputedStyle) Error!void {
    const it = asked.styled(style);
    const value = style.get(.content);
    if (value != .content) {
        const picture = style.get(.list_style_image);
        if (picture == .keyword) return;
        const image = try box_picture.Image.of(&it, picture) orelse return;
        return image.draw(&it, it.box.border);
    }
    const document = documentOf(asked.node) orelse return;
    const content = value.content;
    var which: u32 = 0;
    for (if (content.alternate) |alternate| content.items[0..alternate] else content.items) |*item| {
        if (item.kind != .image) continue;
        if (try generated_pictures.ofContent(document, item, layout_source.idOf(asked.node, layout_source.pseudoNamed(asked.pseudo.?)).id) == null) continue;
        defer which += 1;
        if (which != asked.what.picture) continue;
        const image = try pictureIn(asked, &it, item) orelse return;
        return image.draw(&it, it.box.border);
    }
}

/// The picture that one part of a `content` is; null for a text, and for one that is not there.
fn pictureIn(asked: *const Asked, it: *const box_picture.Asked, item: *const std.meta.Elem(@FieldType(css.style_values.Content, "items"))) Error!?box_picture.Image {
    if (item.kind != .image) return null;
    if (item.image) |own| return box_picture.Image.of(it, own);
    for (item.resource_urls) |*url| if (try asked.picturing.pictureAt(asked.node, url, asked.to)) |picture| return .{ .picture = picture };
    return null;
}

fn documentOf(element: *Instance) ?*Instance {
    const node = bridge.getNodeBase(element) orelse return null;
    return if (node.documentIsLive()) node.documentInstance() else null;
}

/// A drawing in an object or an embed element, where its place is not all of the content box or its root has another size than that: "the width and height of the embedding" go before what its root
/// says (SVG 2 8.6), and it is a replaced element with the size that its root says, for `object-fit` and `object-position`. False where it is as any page.
///
/// APPROXIMATION: the drawing's own viewport stays the content box for its scripts and its style sheets. (Firefox 162 has this; in Chrome 160 and Safari 27.3 the drawing stands in the corner.)
fn embeddedDrawing(asked: *const Asked, style: *const ComputedStyle, document: *Instance) Error!bool {
    const document_node = bridge.getNodeBase(document) orelse return false;
    const root = document_node.firstElementChild() orelse return false;
    const data = element_data.ofNode(root) orelse return false;
    if (!data.name.is(.svg, "svg") or document_node.documentBits().foreign_objects_seen) return false;
    const natural = layout_source.drawingsSize(root.registeredInstance() orelse return false);
    const it = asked.styled(style);
    var by = asked.what.border;
    for (&by, asked.what.padding) |*side, more| side.* += more;
    const area = (try it.edge(&by)).rect;
    if (area.width <= 0 or area.height <= 0) return true;
    const own: box_picture.Natural = .{ .width = if (natural.has_width) natural.width else null, .height = if (natural.has_height) natural.height else null, .ratio = if (natural.ratio > 0) natural.ratio else null };
    const place = try it.placeOfObject(area, own);
    if (it.style.keyword(.object_view_box) == .none and std.meta.eql(place, area) and (own.width orelse area.width) == area.width and (own.height orelse area.height) == area.height) return false;
    var file: Picturing.DrawingFile = .{ .file = null, .owner = asked.node, .is_read = true };
    file.document.set(document);
    defer file.document.release();
    try show(asked, &it, .{ .picture = .{ .width = own.width, .height = own.height, .ratio = own.ratio, .what = .{ .drawing = &file } } });
    return true;
}

/// What is seen of `document`, which another one shows, in `area` of it. It may be laid out for this alone, and then the layout is to hear of what changes in it from here on, as of any
/// page that somebody has asked about (html's `layout_reads.shownDocument`): else the next picture had it as it was in this one (GitHub #2434).
fn listOf(browser: *platform.BrowserPlatform, document: *Instance, area: platform.Rect, to: *dl.Builder) error{OutOfMemory}!void {
    _ = refcount.watchLayout(document);
    _ = platform.displayList(browser, layout_source.nodeId(document), area, to) catch return error.OutOfMemory;
}

/// The page that a frame shows, in its content box: a list of its own in this one's place, by the same renderer.
fn page(asked: *const Asked, style: *const ComputedStyle, document: *Instance) Error!void {
    // (As deep as a page may have frames in frames; one that shows itself has an end.)
    if (platform.capabilities.layout == .unsupported or asked.picturing.depth == 64) return;
    const browser = asked.source.browser orelse return;
    const it = asked.styled(style);
    var by = asked.what.border;
    for (&by, asked.what.padding) |*side, more| side.* += more;
    const inner = try it.edge(&by);
    if (inner.rect.width <= 0 or inner.rect.height <= 0) return;
    asked.picturing.depth += 1;
    defer asked.picturing.depth -= 1;
    try inner.clip(asked.to);
    try asked.to.add(.transform, .translation(inner.rect.x, inner.rect.y));
    if (try canvasInFrame(style, document)) |color| try asked.to.add(.fill_rect, .{ .rect = .of(0, 0, inner.rect.width, inner.rect.height), .paint = .of(color) });
    // (One that stands still for a view transition is seen as it was.)
    if (view_transitions.heldPage(document)) |held| try held.draw(asked.picturing, asked.scratch, asked.to) else try listOf(browser, document, .{ .width = inner.rect.width, .height = inner.rect.height }, asked.to);
    try asked.to.pop();
    try asked.to.pop();
}

/// "If the element color scheme of the element and the element color scheme of the embedded document's root element do not match, then the UA must use an opaque canvas of the Canvas color appropriate
/// to the embedded document's root element's element color scheme instead of a transparent canvas" (CSS Color Adjustment 1 2.4). A frame that nothing was loaded into has none
/// (WPT css-color-adjust/rendering/dark-color-scheme/color-scheme-iframe-background-about-blank.tentative.html).
fn canvasInFrame(style: *const ComputedStyle, document: *Instance) Error!?dl.Color {
    if (document_lifecycle.isInitialAboutBlank(document)) return null;
    const root = (bridge.getNodeBase(document) orelse return null).firstElementChild() orelse return null;
    const held = (style_engine.computedStyle(root.registeredInstance() orelse return null, null) catch return error.OutOfMemory) orelse return null;
    defer held.release();
    return if (held.style.flags.used_color_scheme == style.flags.used_color_scheme) null else systemColor(held.style, .canvas);
}

/// What brings `place` to whole pixels, as the box of any other picture is; null where it is on them. An icon of lines a pixel thick is as sharp then in the middle of a line of
/// text, which has it at a third of one, as by itself: so it is in Blink (SVGRootPainter::TransformToPixelSnappedBorderBox, read for the rule).
fn onPixels(place: svg_geometry.Rect) ?dl.Matrix {
    if (!(place.width > 0 and place.height > 0)) return null;
    const left = @round(place.x);
    const top = @round(place.y);
    const across = @max(1, @round(place.x + place.width) - left) / place.width;
    const down = @max(1, @round(place.y + place.height) - top) / place.height;
    if (across == 1 and down == 1 and left == place.x and top == place.y) return null;
    return .{ .a = @floatCast(across), .b = 0, .c = 0, .d = @floatCast(down), .e = @floatCast(left - place.x * across), .f = @floatCast(top - place.y * down) };
}

/// An svg element of the page: what it draws, in its content box.
fn drawing(asked: *const Asked) Error!void {
    const what = asked.what;
    const node = bridge.getNodeBase(asked.node) orelse return;
    const across = what.border[3] + what.padding[3];
    const down = what.border[0] + what.padding[0];
    const place: svg_geometry.Rect = .{
        .x = what.box.x + across,
        .y = what.box.y + down,
        .width = what.box.width - across - what.border[1] - what.padding[1],
        .height = what.box.height - down - what.border[2] - what.padding[2],
    };
    const its = (try svg_geometry.Drawing.begin(asked.source.allocator, node, place, asked.picturing.drawing_host)) orelse return;
    defer its.end();
    const snap = onPixels(place);
    if (snap) |matrix| try asked.to.add(.transform, matrix);
    var painter: svg_picture.Painter = .{ .drawing = its, .to = asked.to, .scratch = asked.scratch, .writer = asked.what.letters, .picturing = asked.picturing };
    try painter.paint();
    if (snap != null) try asked.to.pop();
}

// What a box is seen through.

/// `clip-path` (CSS Masking 1 5): how many commands it opened.
fn clip(asked: *const Asked, style: *const ComputedStyle) Error!u32 {
    const by_path = try clipByPath(asked, style);
    // `clip` (Masking 1 Appendix A), of an absolutely positioned box alone: how far each side of what is seen is from the box's left or its upper edge.
    const value = style.get(.clip);
    if (value != .text_values or value.text_values.items.len != 4) return by_path;
    const position = style.keyword(.position);
    if (position != .absolute and position != .fixed) return by_path;
    const box = asked.what.box;
    var sides: [4]f64 = .{ 0, box.width, box.height, 0 };
    for (&sides, value.text_values.items) |*side, given| side.* = try box_picture.lengths.of(asked.scratch, given, 0) orelse side.*;
    try asked.to.add(.clip_rect, .{ .shape = .{ .rect = rectOf(.{ .x = box.x + sides[3], .y = box.y + sides[0], .width = sides[1] - sides[3], .height = sides[2] - sides[0] }) } });
    return by_path + 1;
}

/// An element of a drawing that a box's style names, for that box: the coordinates of what is in it begin in the corner of the border box (Masking 1 6 and 9), and those of a foreignObject's box
/// where the drawing's begin.
const Referenced = struct {
    asked: *const Asked,
    drawing: ?*svg_geometry.Drawing = null,
    painter: svg_picture.Painter = undefined,
    box: svg_geometry.Rect = .{},
    viewport: [2]f64 = .{ 0, 0 },
    clipped: svg_geometry.Drawing.Clipped = undefined,
    sheet: svg_picture.Painter.ClipSheet = undefined,

    fn begin(self: *Referenced, element: *NodeBase) Error!bool {
        const asked = self.asked;
        const its = (try svg_geometry.Drawing.beginAlone(asked.source.allocator, svg_geometry.outermostOf(element) orelse return false, asked.picturing.drawing_host)) orelse return false;
        self.drawing = its;
        const box = asked.what.box;
        self.box = .{ .width = box.width, .height = box.height };
        self.viewport = .{ box.width, box.height };
        self.clipped = .{ .box = self.viewport };
        if (isForeign(asked)) if (bridge.getNodeBase(asked.node)) |node| if (try its.bounds(node, .identity, .{})) |own| {
            self.box = own.rect();
            self.viewport = try its.viewportAround(node);
            self.clipped = .{ .node = node };
        };
        self.painter = .{ .drawing = its, .to = asked.to, .scratch = asked.scratch, .corner = .{ box.x - self.box.x, box.y - self.box.y }, .writer = asked.what.letters, .picturing = asked.picturing };
        return true;
    }

    /// Whether the clip path of the box is one that no outline can be made of.
    fn clipSheet(self: *Referenced, style: *const ComputedStyle) Error!bool {
        const value = style.get(.clip_path);
        if (value == .keyword or value == .shape) return false;
        const node = bridge.getNodeBase(self.asked.node) orelse return false;
        const clip_element = svg_geometry.Drawing.referenced(node, value, .clip_path) orelse return false;
        if (!try self.begin(clip_element) or self.painter.sheetOfClip(node, value) == null) return false;
        self.sheet = .{ .painter = &self.painter, .clip = clip_element, .clipped = self.clipped };
        return true;
    }

    fn cut(self: *const Referenced) box_picture.Cut {
        return self.sheet.cut();
    }

    fn end(self: *Referenced) void {
        if (self.drawing) |its| its.end();
    }
};

fn isForeign(asked: *const Asked) bool {
    if (asked.pseudo != null) return false;
    const data = element_data.of(asked.node) orelse return false;
    return data.name.is(.svg, "foreignObject");
}

fn clipByPath(asked: *const Asked, style: *const ComputedStyle) Error!u32 {
    const value = style.get(.clip_path);
    if (value == .keyword) return 0;
    const what = asked.what;
    // (Of an inline box on several lines this is its part on the first one.)
    const box = what.whole;
    if (value != .shape) {
        const node = bridge.getNodeBase(asked.node) orelse return 0;
        var of: Referenced = .{ .asked = asked };
        defer of.end();
        if (!try of.begin(svg_geometry.Drawing.referenced(node, value, .clip_path) orelse return 0)) return 0;
        if (of.painter.sheetOfClip(node, value) != null) return 0;
        return if (try of.painter.clipElement(node, value, of.clipped)) 1 else 0;
    }
    if (isForeign(asked)) {
        // What it says is of the drawing's boxes, which are not those of a box in a page (Shapes 1 3, SVG 2 8.10).
        var of: Referenced = .{ .asked = asked };
        defer of.end();
        if (!try of.begin(bridge.getNodeBase(asked.node) orelse return 0)) return 0;
        var path: canvas_path.Path = .{};
        defer path.deinit(asked.source.allocator);
        const rule = try of.drawing.?.basicShape(of.clipped, value.shape, &path);
        try asked.to.add(.transform, .translation(number(of.painter.corner[0]), number(of.painter.corner[1])));
        try asked.to.add(.clip_path, .{ .path = try pathOf(asked.to, path.commands.items), .rule = if (rule == .evenodd) .evenodd else .nonzero });
        try asked.to.add(.transform, .translation(number(-of.painter.corner[0]), number(-of.painter.corner[1])));
        return 3;
    }
    const all: [4]f64 = @splat(0);
    // Of a CSS box "the used value for fill-box is content-box and for stroke-box and view-box is border-box" (5.1).
    var by = switch (value.shape.box orelse .border_box) {
        .margin_box => outer: {
            var negative = what.margin;
            for (&negative) |*side| side.* = -side.*;
            break :outer negative;
        },
        .padding_box => what.border,
        .content_box, .fill_box => inner: {
            var both = what.border;
            for (&both, what.padding) |*side, more| side.* += more;
            break :inner both;
        },
        else => all,
    };
    const about: clip_shapes.Box = .{ .x = box.x + by[3], .y = box.y + by[0], .width = @max(0, box.width - by[1] - by[3]), .height = @max(0, box.height - by[0] - by[2]) };
    if (value.shape.data == .box) {
        // One that names a box alone has that one's round corners.
        const it = asked.styled(style);
        try (try it.edge(&by)).clip(asked.to);
        return 1;
    }
    var path: canvas_path.Path = .{};
    const rule = try clip_shapes.outline(asked.scratch, value.shape, about, &path);
    try asked.to.add(.clip_path, .{ .path = try pathOf(asked.to, path.commands.items), .rule = if (rule == .evenodd) .evenodd else .nonzero });
    return 1;
}

/// A path as a list has one: an arc is a curve for each quarter of its circle.
pub fn pathOf(to: *dl.Builder, commands: []const canvas_path.Command) Error!u32 {
    try to.beginPath();
    var is_open = false;
    var first: canvas_path.Point = .{ .x = 0, .y = 0 };
    for (commands) |command| {
        if (!is_open and command != .move and command != .close) {
            // (What comes after a closed part begins where that one began.)
            const from = if (command == .arc) command.arc.startPoint() else first;
            try to.moveTo(number(from.x), number(from.y));
            is_open = true;
        }
        switch (command) {
            .move => |p| {
                first = p;
                try to.moveTo(number(p.x), number(p.y));
                is_open = true;
            },
            .line => |p| try to.lineTo(number(p.x), number(p.y)),
            .quad => |q| try to.quadTo(pointOf(q[0]), pointOf(q[1])),
            .cubic => |c| try to.cubicTo(pointOf(c[0]), pointOf(c[1]), pointOf(c[2])),
            .arc => |arc| try addArc(to, arc),
            .close => if (is_open) {
                try to.close();
                is_open = false;
            },
        }
    }
    return to.endPath();
}

fn addArc(to: *dl.Builder, arc: canvas_path.Arc) Error!void {
    const from = arc.startPoint();
    try to.lineTo(number(from.x), number(from.y));
    const parts = @max(1, @ceil(@abs(arc.sweep) / (std.math.pi / 2.0) - 1e-9));
    const step = arc.sweep / parts;
    const reach = 4.0 / 3.0 * @tan(step / 4);
    var angle = arc.start;
    for (0..@intFromFloat(@min(parts, 1024))) |_| {
        const next = angle + step;
        const a = arc.transform.apply(.{ .x = @cos(angle) - reach * @sin(angle), .y = @sin(angle) + reach * @cos(angle) });
        const b = arc.transform.apply(.{ .x = @cos(next) + reach * @sin(next), .y = @sin(next) - reach * @cos(next) });
        try to.cubicTo(pointOf(a), pointOf(b), pointOf(arc.pointAt(next)));
        angle = next;
    }
}

// Its letters.

/// What `text-overflow` or `block-ellipsis` puts where a line ends: "…" or a string, and nothing for `clip` and `no-ellipsis`. "If two values are specified, the first value applies to the line-left
/// edge, and the second value to the line-right edge" (CSS Overflow 4 4.1): of a line from right to left the first one is the end.
pub fn endOf(keep: Allocator, value: css.style_values.Value, is_turned: bool) Allocator.Error![]const u8 {
    const dots = "\u{2026}";
    if (value == .keyword) return if (value.keyword == .ellipsis) dots else "";
    if (value != .text) return "";
    // (It is kept as it is written.)
    var tokenizer: css.tokenizer.Tokenizer = .init(value.text.bytes);
    var ends = [2]?[]const u8{ null, null };
    for (&ends) |*end| {
        var token = tokenizer.next();
        while (token.token_type == .whitespace) token = tokenizer.next();
        end.* = switch (token.token_type) {
            .ident => if (std.mem.eql(u8, token.value, "ellipsis")) dots else "",
            .string => written: {
                const words = try css.tokenizer.decode(keep, token.stringContents());
                // (They are on one line: a line break in them is a space.)
                for (words) |*byte| if (byte.* < ' ') {
                    byte.* = ' ';
                };
                break :written words;
            },
            else => null,
        };
    }
    return (if (is_turned) ends[0] else ends[1] orelse ends[0]) orelse "";
}

/// Whether what cuts off the lines of `element` is `-webkit-line-clamp`, of it or of what it is in.
fn clampsAsOfOld(source: *Source, element: *Instance) Error!bool {
    var at: ?*Instance = element;
    while (at) |own| : (at = source.elementAround(own)) {
        const held = (try source.readStyleOf(own, null)) orelse return false;
        defer held.release();
        switch (held.style.keyword(.@"continue")) {
            .normal => {},
            else => |how| return how == ._webkit_legacy,
        }
    }
    return false;
}

/// Whether text in `element` is seen by what is behind it alone (`background-clip: text`).
fn isCutOut(source: *Source, element: *Instance) Error!bool {
    var at: ?*Instance = element;
    while (at) |own| : (at = source.elementAround(own)) {
        const held = (try source.readStyleOf(own, null)) orelse return false;
        defer held.release();
        if (box_picture.cutsBackground(held.style)) return true;
    }
    return false;
}

/// The colour of the letters of `style`.
pub fn lettersColor(style: *const ComputedStyle) dl.Color {
    return box_picture.color.used(style, ._webkit_text_fill_color);
}

/// How the letters of a text look that is in `element`, or its pseudo-element; false where nobody sees them.
pub fn textLook(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance, pseudo: ?[]const u8, out: *platform.TextLook) Error!bool {
    const held = (try source.readStyleOf(element, pseudo)) orelse return false;
    defer held.release();
    const style = held.style;
    const is_turned = style.keyword(.direction) == .rtl;
    // (Not of a field that somebody writes in: Chrome 160, Firefox 162 and Safari 27.3.)
    const cut_end = try endOf(picturing.keep, style.get(.text_overflow), is_turned);
    if (cut_end.len != 0 and !@import("caret_paint.zig").isWrittenIn(element)) out.cut_end = .from(cut_end);
    out.clamp_end = .from(try endOf(picturing.keep, style.get(.block_ellipsis), is_turned));
    if (out.clamp_end.len != 0) out.clamps_by_letter = try clampsAsOfOld(source, element);
    if (style.keyword(.visibility) == .hidden or style.keyword(.visibility) == .collapse) return false;
    out.color = box_picture.color.used(style, ._webkit_text_fill_color);
    out.stroke = try box_picture.lengths.of(scratch, style.get(._webkit_text_stroke_width), 0) orelse 0;
    if (out.stroke > 0) out.stroke_color = box_picture.color.used(style, ._webkit_text_stroke_color);
    out.gaps = switch (style.keyword(.text_decoration_skip_ink)) {
        .none => .none,
        .all => .all,
        else => .letters,
    };
    if (bridge.getNodeBase(element)) |node| {
        out.language = .from(@import("selector_matching.zig").languageOf(node));
        const waits = try @import("style/layout_fonts.zig").waitsOf(picturing.keep, node, style);
        out.waits = waits.ptr;
        out.wait_count = @intCast(waits.len);
    }
    if (style.get(.font_palette) != .keyword or style.keyword(.font_palette) != .normal) {
        const palettes = try @import("font_palettes.zig").of(picturing.keep, style, documentOf(element));
        out.palettes = palettes.ptr;
        out.palette_count = @intCast(palettes.len);
    }
    out.may_embolden = style.keyword(.font_synthesis_weight) != .none;
    out.may_lean = style.keyword(.font_synthesis_style) != .none;
    out.emphasis = layout_source.emphasisMark(style.get(.text_emphasis_style));
    if (out.emphasis != 0) {
        out.emphasis_color = box_picture.color.used(style, .text_emphasis_color);
        out.emphasis_under = layout_source.emphasisIsUnder(style, bridge.getNodeBase(element));
    }
    try shadowsOf(picturing, scratch, style);
    try linesOf(source, picturing, scratch, element, style, pseudo != null);
    if (picturing.marks) |marks| if (!marks.has_backgrounds and style.keyword(.print_color_adjust) != .exact) {
        const color = out.color;
        out.color = if (color.alpha == 0 and out.stroke == 0 and try isCutOut(source, element)) .black else print_marks.readable(color);
        for (picturing.lines.items) |*line| if (std.meta.eql(line.color, color)) {
            line.color = out.color;
        };
    };
    if (picturing.shadows.items.len != 0) {
        out.shadows = picturing.shadows.items.ptr;
        out.shadow_count = @intCast(picturing.shadows.items.len);
    }
    if (picturing.lines.items.len != 0) {
        out.lines = picturing.lines.items.ptr;
        out.line_count = @intCast(picturing.lines.items.len);
    }
    return true;
}

/// How strong a colour is over a picture that is selected or highlighted with it, where it would hide that: Chrome 160 has it so; Firefox 162 and Safari 27.3 have a colour over it too, and no text says
/// what is there.
const over_picture = 0.6;

/// The colours of the highlights that a picture is in, over it.
fn highlighted(asked: *const Asked) Error!void {
    const document = documentOf(asked.node) orelse return;
    const all = try highlightsOf(asked.picturing, document);
    if (all.texts.count() == 0) return;
    const marks = all.partsOf(bridge.getNodeBase(asked.node) orelse return);
    if (marks.len == 0) return;
    var color = dl.Color.black.withAlpha(0);
    for (marks) |*mark| {
        const layer = &all.layers.items[mark.layer];
        if (layer.is_selection and !selects(asked.source, asked.node)) continue;
        const held = (try asked.source.readStyleOf(asked.node, layer.name)) orelse continue;
        defer held.release();
        const plain = if (held.style.flags.has_own_look) null else layer.plain;
        color = over(if (plain) |colors| systemColor(held.style, colors[0]) else box_picture.color.used(held.style, .background_color), color);
    }
    if (color.alpha == 0) return;
    const what = asked.what;
    var place = what.box;
    place.x += what.border[3] + what.padding[3];
    place.y += what.border[0] + what.padding[0];
    place.width = @max(0, place.width - what.border[1] - what.border[3] - what.padding[1] - what.padding[3]);
    place.height = @max(0, place.height - what.border[0] - what.border[2] - what.padding[0] - what.padding[2]);
    try asked.to.add(.fill_rect, .{ .rect = rectOf(place), .paint = .of(if (color.alpha == 1) color.withAlpha(over_picture) else color) });
}

fn highlightsOf(picturing: *Picturing, document: *Instance) Error!*const highlight_paint.Highlights {
    const entry = try picturing.highlighted.getOrPut(picturing.keep, document);
    if (!entry.found_existing) entry.value_ptr.* = try .of(picturing.keep, document);
    return entry.value_ptr;
}

/// The parts of `text`, a Text in `element`, that are highlighted (highlight_paint.zig), each with all that is on it: the backgrounds one on another, the colour of the uppermost
/// that has one, and the lines and the shadows of every one (CSS Pseudo 4 3.6).
pub fn textParts(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance, text: *NodeBase, out: *platform.TextLook) Error!void {
    const document = documentOf(element) orelse return;
    const all = try highlightsOf(picturing, document);
    return partsBy(source, picturing, scratch, element, all.layers.items, all.partsOf(text), out);
}

/// The same of the text in the field `field`, of which the bytes `selected` are selected.
pub fn fieldParts(source: *Source, picturing: *Picturing, scratch: Allocator, field: *Instance, selected: [2]u32, out: *platform.TextLook) Error!void {
    return partsBy(source, picturing, scratch, field, &.{.{ .name = "selection", .is_selection = true, .plain = highlight_paint.selection_colors }}, &.{.{ .layer = 0, .from = selected[0], .to = selected[1] }}, out);
}

fn partsBy(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance, layers: []const highlight_paint.Highlights.Layer, marks: []const highlight_paint.Highlights.Part, out: *platform.TextLook) Error!void {
    if (marks.len == 0) return;
    var edges: std.ArrayList(u32) = .empty;
    for (marks) |*mark| try edges.appendSlice(scratch, &.{ mark.from, mark.to });
    sorting.unstable(u32, edges.items, {}, std.sort.asc(u32));
    const styles = try scratch.alloc(?style_engine.HeldStyle, layers.len);
    @memset(styles, null);
    defer for (styles) |held| if (held) |own| own.release();
    for (marks) |*mark| if (styles[mark.layer] == null) {
        // "none: the content ... must not be selected" (CSS UI 4 6.1): what a selection goes over all the same nobody sees selected.
        if (layers[mark.layer].is_selection and !selects(source, element)) continue;
        styles[mark.layer] = try source.readStyleOf(element, layers[mark.layer].name);
    };
    var parts: std.ArrayList(platform.TextPart) = .empty;
    for (edges.items[0 .. edges.items.len - 1], edges.items[1..]) |from, to| {
        if (from == to) continue;
        var part: platform.TextPart = .{ .from = from, .to = to, .look = out.* };
        var any = false;
        dropping.all(&picturing.lines);
        var shadows: std.ArrayList(platform.TextShadow) = .empty;
        for (layers, styles, 0..) |*layer, held, i| {
            for (marks) |*mark| {
                if (mark.layer == i and mark.from <= from and mark.to >= to) break;
            } else continue;
            const style = (held orelse continue).style;
            any = true;
            var background = box_picture.color.used(style, .background_color);
            // What no rule says anything of has the system's colours (CSS Pseudo-Elements 4 3.3.1).
            const plain = if (style.flags.has_own_look) null else layer.plain;
            if (plain) |colors| {
                background = systemColor(style, colors[0]);
                part.look.color = systemColor(style, colors[1]);
            }
            part.background = over(background, part.background);
            // 3.2: "Vendor-prefixed properties such as -webkit-text-fill-color are not applicable to the highlight pseudo-elements." (The letters have no outline then either, whatever they have beside
            // it: Chrome 160, Firefox 162 and Safari 27.3.)
            if (plain == null and !style.flags.highlight_current_color) part.look.color = box_picture.color.used(style, .color);
            if (!layer.is_selection or style.flags.has_own_look) part.look.stroke = 0;
            try addLines(picturing, scratch, style, element);
            try shadowsOf(picturing, scratch, style);
            try shadows.appendSlice(scratch, picturing.shadows.items);
        }
        if (!any) continue;
        const lines = try picturing.keep.dupe(platform.TextLine, picturing.lines.items);
        part.look.lines = lines.ptr;
        part.look.line_count = @intCast(lines.len);
        const thrown = try picturing.keep.dupe(platform.TextShadow, shadows.items);
        part.look.shadows = thrown.ptr;
        part.look.shadow_count = @intCast(thrown.len);
        try parts.append(picturing.keep, part);
    }
    out.parts = parts.items.ptr;
    out.part_count = @intCast(parts.items.len);
}

/// Whether a selection shows the text of `element` selected: `user-select` is not inherited, but `auto` "computes to none if the computed value on the parent is none". What is inert is as with
/// `none` ("the user agent must act as if the node were absent for the purposes of targeting user interaction events, may ignore the node for the purposes of [...] text selection", HTML 6.3).
fn selects(source: *Source, element: *Instance) bool {
    if (@import("html").focus.isHostInert(element)) return false;
    var at: ?*NodeBase = bridge.getNodeBase(element);
    while (at) |node| : (at = node.parent_node) {
        if (node.node_type != NodeBase.ELEMENT_NODE) return true;
        const held = (source.readStyleOf(node.instance(), null) catch return true) orelse return true;
        defer held.release();
        switch (held.style.keyword(.user_select)) {
            .none => return false,
            .auto => {},
            else => return true,
        }
    }
    return true;
}

/// `color` on `under`.
fn systemColor(style: *const ComputedStyle, color: css.color.SystemColor) dl.Color {
    return box_picture.color.of(color.colorIn(style.flags.used_color_scheme, style.flags.forced_colors_active));
}

fn over(color: dl.Color, under: dl.Color) dl.Color {
    const alpha = color.alpha + under.alpha * (1 - color.alpha);
    if (alpha <= 0) return color;
    const rest = under.alpha * (1 - color.alpha);
    return .{ .red = (color.red * color.alpha + under.red * rest) / alpha, .green = (color.green * color.alpha + under.green * rest) / alpha, .blue = (color.blue * color.alpha + under.blue * rest) / alpha, .alpha = alpha };
}

/// What control `element` says, in the colour that it says it in (LayoutSource.controlLabel): false where it says nothing. `into` has the text.
pub fn controlLabel(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance, into: *std.ArrayList(u8), out: *platform.ControlLabel) Error!bool {
    dropping.all(into);
    if (!try control_paint.label(element, source.allocator, into)) return false;
    const kind = control_paint.kindOf(element);
    // (Of a drop-down box no other element has the text: a field's own is the layout's.)
    const styled = try source.readStyleOf(element, if (kind == .text or kind == .area) "placeholder" else null) orelse return false;
    defer styled.release();
    if (kind == .select or kind == .text or kind == .area) try layout_source.labelShown(source.allocator, element, styled.style, into);
    if (!try textLook(source, picturing, scratch, element, null, &out.look)) return false;
    if (kind == .text or kind == .area) {
        out.look.color = box_picture.color.used(styled.style, ._webkit_text_fill_color);
        const opacity = styled.style.get(.opacity);
        if (opacity == .number) out.look.color.alpha *= @floatCast(std.math.clamp(opacity.number, 0, 1));
    }
    out.text = .from(into.items);
    return true;
}

fn shadowsOf(picturing: *Picturing, scratch: Allocator, style: *const ComputedStyle) Error!void {
    dropping.all(&picturing.shadows);
    const value = style.get(.text_shadow);
    if (value != .text_shadow) return;
    for (value.text_shadow.items) |*shadow| {
        var numbers: [3]f64 = @splat(0);
        for (shadow.lengths[0..shadow.count], numbers[0..shadow.count]) |length, *to| to.* = try box_picture.lengths.of(scratch, length, 0) orelse 0;
        const color = if (shadow.color) |own| try box_picture.color.within(scratch, style, own) else box_picture.color.used(style, .color);
        try picturing.shadows.append(picturing.keep, .{ .x = numbers[0], .y = numbers[1], .blur = @max(0, numbers[2]), .color = color });
    }
}

/// CSS Text Decoration 3 2.1: the lines of the element and of those around it: they go on "to all in-flow inline-level boxes" in an element, and to its blocks, and "are not propagated
/// to floating and absolutely positioned descendants, nor to the contents of atomic inline-level descendants such as inline blocks and inline tables".
fn linesOf(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance, own: *const ComputedStyle, is_pseudo: bool) Error!void {
    dropping.all(&picturing.lines);
    try addLines(picturing, scratch, own, element);
    if (!is_pseudo) for (picturing.lines.items) |*line| {
        line.owner = layout_source.idOf(element, .none);
    };
    if (endsLines(own) or !is_pseudo and try addBlockLines(source, picturing, scratch, element)) return;
    var at: ?*Instance = if (is_pseudo) element else source.elementAround(element);
    while (at) |around| : (at = source.elementAround(around)) {
        const held = (try source.readStyleOf(around, null)) orelse break;
        defer held.release();
        const before = picturing.lines.items.len;
        try addLines(picturing, scratch, held.style, around);
        for (picturing.lines.items[before..]) |*line| line.owner = layout_source.idOf(around, .none);
        if (endsLines(held.style) or try addBlockLines(source, picturing, scratch, around)) break;
    }
    std.mem.reverse(platform.TextLine, picturing.lines.items);
}

/// The lines of the block whose first line is asked of, if `element` is that: its style there is that of its own ::first-line, and around this are those of the blocks around it, and the block itself. Whether
/// they go no farther.
fn addBlockLines(source: *Source, picturing: *Picturing, scratch: Allocator, element: *Instance) Error!bool {
    if (!source.line.isOn()) return false;
    const id = layout_source.idOf(element, .none);
    if (source.line.holder.id != id.id) return false;
    const layers = source.line.layers.items;
    var i = layers.len -| 1;
    while (i > 0) {
        i -= 1;
        try addLines(picturing, scratch, layers[i].held.style, element);
    }
    const held = (try source.styleAnywhere(element, null)) orelse return true;
    defer held.release();
    const before = picturing.lines.items.len;
    try addLines(picturing, scratch, held.style, element);
    for (picturing.lines.items[before..]) |*line| line.owner = id;
    return endsLines(held.style);
}

fn endsLines(style: *const ComputedStyle) bool {
    // (It has no box that would.)
    if (style.display().box == .contents) return false;
    const position = style.keyword(.position);
    if (position == .absolute or position == .fixed or style.keyword(.float) != .none) return true;
    const display = style.display();
    // "Propagated to a ruby container, the decorations are propagated only to the ruby base."
    if (display.box == .internal) return display.internal == .ruby_text or display.internal == .ruby_text_container;
    return display.box == .normal and display.outer == .inline_ and display.inner != .flow and display.inner != .ruby;
}

/// Whether the language of `element` has the underline of a column at its right where nothing says a side: "The user agent may use any algorithm" there, and the text's own example has it so for
/// Japanese and Korean, and at the left for Chinese (CSS Text Decoration 4 2.7). So have it Chrome 160, Firefox 162 and Safari 27.3 for Japanese (WPT text-underline-position-vertical-ja.html).
fn isUnderlinedAtTheRight(element: *Instance) bool {
    const node = bridge.getNodeBase(element) orelse return false;
    const tag = std.mem.sliceTo(@import("selector_matching.zig").languageOf(node), '-');
    return std.ascii.eqlIgnoreCase(tag, "ja") or std.ascii.eqlIgnoreCase(tag, "ko");
}

/// `element`: whose language the text is in.
fn addLines(picturing: *Picturing, scratch: Allocator, style: *const ComputedStyle, element: *Instance) Error!void {
    // "Propagated to all in-flow ... boxes" that a box has: an element without one has no line for them.
    if (style.display().box == .contents) return;
    const value = style.get(.text_decoration_line);
    var wanted: [4]css.style_values.Keyword = @splat(.none);
    var count: usize = 0;
    switch (value) {
        .keyword => |keyword| {
            if (keyword == .none) return;
            wanted[0] = keyword;
            count = 1;
        },
        .decoration_keywords => |all| {
            wanted = all.items;
            count = all.count;
        },
        else => return,
    }
    const size = try box_picture.lengths.of(scratch, style.get(.font_size), 0) orelse 16;
    const nan = std.math.nan(f64);
    const place = style.get(.text_underline_position);
    const is_below = switch (place) {
        .keyword => |keyword| keyword == .under,
        .decoration_keywords => |all| std.mem.indexOfScalar(css.style_values.Keyword, all.items[0..all.count], .under) != null,
        else => false,
    };
    const by_font = switch (place) {
        .keyword => |keyword| keyword == .from_font,
        .decoration_keywords => |all| std.mem.indexOfScalar(css.style_values.Keyword, all.items[0..all.count], .from_font) != null,
        else => false,
    };
    // "In vertical typographic modes [...] the underline is aligned as for under, except it is always aligned to the right edge of the text. If this causes the underline to be drawn on the "over" side of
    // the text, then an overline also switches sides and is drawn on the "under" side" (CSS Text Decoration 4 2.6).
    const mode = style.keyword(.writing_mode);
    // (Lines that go down with every letter on its side are set as horizontal ones: `text-orientation: sideways` in Chrome 160, Firefox 162 and Safari 27.3.)
    const is_across = (mode == .vertical_rl or mode == .vertical_lr) and style.keyword(.text_orientation) != .sideways and switch (place) {
        .keyword => |keyword| keyword == .right or keyword != .left and isUnderlinedAtTheRight(element),
        .decoration_keywords => |all| for (all.items[0..all.count]) |keyword| {
            if (keyword == .left or keyword == .right) break keyword == .right;
        } else isUnderlinedAtTheRight(element),
        else => false,
    };
    var inset: [2]f64 = @splat(0);
    var inset_percent: [2]f64 = @splat(0);
    switch (style.get(.text_decoration_inset)) {
        // "The UA chooses a starting and an ending offset of the line decoration so as, e.g., two adjacent underlined elements do not appear to have a single underline."
        .keyword => |keyword| if (keyword == .auto) {
            inset = @splat(@max(1, size / 16));
        },
        .text_values => |both| if (both.items.len == 2) for (&inset, &inset_percent, both.items) |*to, *percent, side| {
            to.* = try box_picture.lengths.of(scratch, side, 0) orelse 0;
            percent.* = (try box_picture.lengths.of(scratch, side, 100) orelse 0) - to.*;
        },
        else => {},
    }
    for (wanted[0..count]) |keyword| {
        const where: platform.TextLine.Where = switch (keyword) {
            .underline => .under,
            .overline => .over,
            .line_through => .through,
            else => continue,
        };
        try picturing.lines.append(picturing.keep, .{
            .where = where,
            .style = switch (style.keyword(.text_decoration_style)) {
                .double => .double,
                .dotted => .dotted,
                .dashed => .dashed,
                .wavy => .wavy,
                else => .solid,
            },
            .color = box_picture.color.used(style, .text_decoration_color),
            .thickness = try box_picture.lengths.of(scratch, style.get(.text_decoration_thickness), size) orelse nan,
            .offset = if (where == .under) try box_picture.lengths.of(scratch, style.get(.text_underline_offset), size) orelse nan else nan,
            .font_size = size,
            .is_below = is_below and where == .under,
            .place_by_font = by_font and where == .under,
            .thickness_by_font = style.get(.text_decoration_thickness).isKeyword(.from_font),
            .is_across = is_across and where != .through,
            .inset = inset,
            .inset_percent = inset_percent,
            .clones = style.keyword(.box_decoration_break) == .clone,
        });
    }
}

fn rectOf(rect: platform.Rect) dl.Rect {
    return .of(number(rect.x), number(rect.y), number(@max(0, rect.width)), number(@max(0, rect.height)));
}

fn pointOf(p: canvas_path.Point) dl.Point {
    return .{ .x = number(p.x), .y = number(p.y) };
}

/// A number that a list may have: none that is infinite.
fn number(n: f64) f32 {
    return @floatCast(std.math.clamp(if (std.math.isNan(n)) 0 else n, -1e9, 1e9));
}
