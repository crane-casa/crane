//! A tab's picture as a file (GitHub #717): what `crane --screenshot` and Page.captureScreenshot ask of a top-level traversable. The picture is the HTML engine's
//! (html.page_picture). On the Browser's thread, between tasks.

const std = @import("std");
const builtin = @import("builtin");
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const platform = @import("platform");
const runtime = @import("runtime");
const rendering = @import("rendering.zig");
const Browser = @import("Browser.zig").Browser;

const Allocator = std.mem.Allocator;

pub const Request = struct {
    /// Of the page, in the coordinates of the viewport; null: what the window shows.
    area: ?platform.Rect = null,
    /// How many pixels a CSS pixel has.
    scale: f64 = 1,
    /// And how many the device has: the sides of boxes are on whole ones of those, and blended where the picture has fewer. Null: as many as the picture.
    device_scale: ?f64 = null,
    /// What is under the page where it has no background; a colour that is see-through leaves the picture so.
    background: platform.display_list.Color = .white,
    mime_type: []const u8 = "image/png",
    /// 0 to 1, for a format that has one; less than 0: the format's own.
    quality: f64 = -1,
};

/// A picture of a page that has just opened waits for what still moves and ends within so many milliseconds: a button that takes its colour, a menu that unfolds. What goes on
/// for longer is seen as it stands.
const soon_ms = 1000;

/// And for so many frames, as long as the page has another one coming: many a framework draws its first picture in an animation frame, or in the one after it. One that asks for a frame in each frame
/// is seen in the last of these.
const first_frames = 8;

/// And an image that it shows is waited for so many milliseconds after that, if its answer is slow: a white box in its place is what nobody wants a picture of.
const image_ms = 5000;

/// One who waits for the frame that a tab has coming. What the page does there is in its picture: WebDriver 2 17.1 (Take Screenshot) has the picture made when the animation frame callbacks have run, and Chrome
/// 160 makes Page.captureScreenshot's of the next frame that is drawn.
pub const Coming = struct {
    allocator: Allocator,
    browser: *Browser,
    id: u64,
    context: *anyopaque,
    then: *const fn (context: *anyopaque) void,
    timers: runtime.TimerInterface,
    timer: runtime.TimerId = 0,
    /// When the update before it began.
    before: i64,
    looks: u32 = 0,

    const look_ms = 4;
    /// A page whose frames take longer than that is seen as it stands.
    const most_looks = 125;

    /// `then(context)` is called once, when that frame of traversable `id` is over. Null: none is coming, the page is seen as it is, and nobody is called.
    pub fn of(browser: *Browser, id: u64, allocator: Allocator, context: *anyopaque, then: *const fn (context: *anyopaque) void) Allocator.Error!?*Coming {
        const document = shownIn(browser, id) orelse return null;
        if (!rendering.renderingExpectedOf(document)) return null;
        const timers = (browser.event_loop orelse return null).timerInterface() orelse return null;
        const self = try allocator.create(Coming);
        self.* = .{ .allocator = allocator, .browser = browser, .id = id, .context = context, .then = then, .timers = timers, .before = rendering.lastUpdateOf(document) };
        self.timer = self.timers.setTimeout(look_ms, look, self);
        if (self.timer != 0) return self;
        allocator.destroy(self);
        return null;
    }

    /// Nobody is to be called.
    pub fn drop(self: *Coming) void {
        _ = self.timers.clearTimeout(self.timer);
        self.allocator.destroy(self);
    }

    fn look(data: ?*anyopaque) void {
        const self: *Coming = @ptrCast(@alignCast(data.?));
        self.looks += 1;
        const is_over = if (shownIn(self.browser, self.id)) |document| rendering.lastUpdateOf(document) != self.before else true;
        if (!is_over and self.looks < most_looks) {
            self.timer = self.timers.setTimeout(look_ms, look, self);
            if (self.timer != 0) return;
        }
        const context, const then = .{ self.context, self.then };
        self.allocator.destroy(self);
        then(context);
    }
};

/// The document that traversable `id` shows; null where it has none.
fn shownIn(browser: *Browser, id: u64) ?*runtime.Instance {
    return interfaces.Window.get_document(browser.traversableWindow(id) orelse return null) catch null;
}

/// Whether nothing is on its way to traversable `id`'s page or to a frame of it, and each picture that has come has been read.
fn isAtRest(browser: *Browser, id: u64) bool {
    return isNothingOnItsWay(browser, id, Browser.networkRequestsInFlight);
}

/// The same of what the page shows alone, its pictures, sheets and fonts: a request that a script has open may be open for as long as the page is.
pub fn hasWhatItShows(browser: *Browser, id: u64) bool {
    return isNothingOnItsWay(browser, id, Browser.shownRequestsInFlight);
}

fn isNothingOnItsWay(browser: *Browser, id: u64, comptime inFlight: fn (*Browser, u64) u32) bool {
    const document = shownIn(browser, id) orelse return true;
    if (inFlight(browser, id) != 0) return false;
    var documents = dom.navigables.inclusiveDescendantDocuments(document, browser.allocator);
    defer documents.deinit(browser.allocator);
    for (documents.items) |entry| if (entry.browsing_context) |context| if (inFlight(browser, context.id) != 0) return false;
    return !awaitsImage(documents.items);
}

/// Whether an image of one of `documents` is on its way or not read.
fn awaitsImage(documents: []const dom.navigables.DocumentEntry) bool {
    for (documents) |entry| if (runtime.SlabAllocator.generationOf(entry.document) == entry.generation and html.page_picture.awaitsImage(entry.document)) return true;
    return false;
}

/// One who waits until nothing moves in a tab that ends soon, its first frames are over and what these asked for has come, or for half a second longer than that, whatever a page
/// begins meanwhile; then, for `image_ms`, until no image is on its way. It looks by timers, so the event loop goes on: a command of a client's waits so in the page's own process, whichever that is
/// (`Crane._craneSettle`, devtools/domains/crane_content.zig).
///
/// (What a page loads when it is near the window - `loading=lazy`, a script with an intersection observer - is asked for in such a frame, after the load event, and Chrome 160 has it in its picture.)
///
/// For `crane --screenshot`, where nobody can wait as long as he likes. Chrome 160's own is taken 80 to 240 ms after the load event, so that a transition of 120 ms is over in
/// it most often, and Firefox 162's at the load event, with every transition at its beginning; Safari has no such command.
pub const Settling = struct {
    allocator: Allocator,
    browser: *Browser,
    id: u64,
    context: *anyopaque,
    then: *const fn (context: *anyopaque) void,
    timers: runtime.TimerInterface,
    timer: runtime.TimerId = 0,
    frames: u32 = 0,
    last: ?i64 = null,
    /// Something was on its way.
    has_asked: bool = false,
    /// Since when nothing moves (platform.monotonicMillis); null: something does.
    still_since: ?i64 = null,
    /// It is seen as it stands from then on, but for its images, until `images_until`.
    until: i64,
    /// Nothing is waited for but the smooth scrolls (`ofScrolls`).
    scrolls_alone: bool = false,
    images_until: ?i64 = null,

    const look_ms = 4;

    /// `then(context)` is called once, from a timer. Null: there is nothing to wait for, and nobody is called.
    pub fn of(browser: *Browser, id: u64, allocator: Allocator, context: *anyopaque, then: *const fn (context: *anyopaque) void) Allocator.Error!?*Settling {
        const document = shownIn(browser, id) orelse return null;
        const timers = (browser.event_loop orelse return null).timerInterface() orelse return null;
        // (A picture is of a frame, and what is near the window is found in one.)
        dom.update_the_rendering.requestFrame(document);
        const self = try allocator.create(Settling);
        self.* = .{ .allocator = allocator, .browser = browser, .id = id, .context = context, .then = then, .timers = timers, .until = platform.monotonicMillis() + soon_ms + 500 };
        self.timer = self.timers.setTimeout(look_ms, look, self);
        if (self.timer != 0) return self;
        allocator.destroy(self);
        return null;
    }

    /// The same for the smooth scrolls alone (dom.smooth_scrolls): null where there is none.
    pub fn ofScrolls(browser: *Browser, id: u64, allocator: Allocator, context: *anyopaque, then: *const fn (context: *anyopaque) void) Allocator.Error!?*Settling {
        if (!scrolls(browser, id)) return null;
        const self = try of(browser, id, allocator, context, then) orelse return null;
        self.scrolls_alone = true;
        return self;
    }

    /// Nobody is to be called.
    pub fn drop(self: *Settling) void {
        _ = self.timers.clearTimeout(self.timer);
        self.allocator.destroy(self);
    }

    fn look(data: ?*anyopaque) void {
        const self: *Settling = @ptrCast(@alignCast(data.?));
        if (!self.isOver(platform.monotonicMillis())) {
            self.timer = self.timers.setTimeout(look_ms, look, self);
            if (self.timer != 0) return;
        }
        const context, const then = .{ self.context, self.then };
        self.allocator.destroy(self);
        then(context);
    }

    fn isOver(self: *Settling, now: i64) bool {
        if (self.scrolls_alone) return now >= self.until or !scrolls(self.browser, self.id);
        if (self.images_until == null and now < self.until) {
            if (self.moves()) {
                self.still_since = null;
                return false;
            }
            const since = self.still_since orelse now;
            self.still_since = since;
            // What a frame found waits in the tasks behind it, and a picture that has come is read before it is there.
            const quiet_ms: i64 = if (self.has_asked) 50 else 5;
            return now - since >= quiet_ms;
        }
        const images_until = self.images_until orelse now + image_ms;
        self.images_until = images_until;
        if (now >= images_until) return true;
        var documents = dom.navigables.inclusiveDescendantDocuments(shownIn(self.browser, self.id) orelse return true, self.browser.allocator);
        defer documents.deinit(self.browser.allocator);
        return !awaitsImage(documents.items);
    }

    fn moves(self: *Settling) bool {
        if (shownIn(self.browser, self.id)) |document| {
            const last = rendering.lastUpdateOf(document);
            self.frames += @intFromBool(last != self.last orelse last);
            self.last = last;
            if (self.frames < first_frames and rendering.renderingExpectedOf(document)) return true;
            if (!isAtRest(self.browser, self.id)) {
                self.has_asked = true;
                return true;
            }
        }
        const navigables = dom.browser_state.existingNavigablesIn(self.browser.scope) orelse return false;
        for (navigables.contexts()) |bc| {
            var top = bc;
            while (top.parent) |parent| top = parent;
            if (top.id != self.id) continue;
            const document: *runtime.Instance = @ptrCast(@alignCast(bc.getActiveDocument() orelse continue));
            // Its styles are computed for it: with them its transitions begin.
            _ = html.page_picture.isShown(document);
            if (dom.animations.registry.restWithin(document, soon_ms) > 0) return true;
        }
        return scrolls(self.browser, self.id);
    }

    /// Whether a box of the tab is on its way.
    fn scrolls(browser: *Browser, id: u64) bool {
        return dom.smooth_scrolls.anyInTab(shownIn(browser, id) orelse return false);
    }
};

/// Turns the event loop until traversable `id` has settled (`Settling`). From outside of any task.
pub fn settle(browser: *Browser, id: u64) !void {
    const Rest = struct {
        is_over: bool = false,

        fn over(context: *anyopaque) void {
            const self: *@This() = @ptrCast(@alignCast(context));
            self.is_over = true;
        }

        fn met(context: *anyopaque) bool {
            const self: *@This() = @ptrCast(@alignCast(context));
            return self.is_over;
        }
    };
    var rest: Rest = .{};
    const settling = try Settling.of(browser, id, browser.allocator, &rest, Rest.over) orelse return;
    // (It has a limit of its own, and is there after this one where the Browser has crashed.)
    defer if (!rest.is_over) settling.drop();
    _ = try browser.spinEventLoopUntil(.{ .context = &rest, .met = Rest.met }, 2 * (soon_ms + 500 + image_ms));
}

/// What traversable `id` shows as a picture's file, OWNED by `allocator`. error.NoDocument where it shows none, or nothing draws it; error.TooLarge for more pixels than a
/// picture may have (html.page_picture.most_pixels).
pub fn ofTraversable(browser: *Browser, id: u64, allocator: Allocator, request: Request) anyerror![]const u8 {
    if (platform.capabilities.image_encoding == .unsupported) return error.NotSupported;
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const document = try interfaces.Window.get_document(window);
    const area: platform.Rect = request.area orelse .{ .width = @floatFromInt(try interfaces.Window.get_innerWidth(window)), .height = @floatFromInt(try interfaces.Window.get_innerHeight(window)) };
    var picture = (try html.page_picture.of(document, area, allocator)) orelse return error.NoDocument;
    defer picture.deinit();
    return encoded(&picture, area, allocator, request);
}

/// `picture`, which is one of `area`, as a file, OWNED by `allocator`: in the size, on the ground and in the format of `request`. error.TooLarge as `ofTraversable`.
pub fn encoded(picture: *const html.page_picture.Picture, area: platform.Rect, allocator: Allocator, request: Request) anyerror![]const u8 {
    if (platform.capabilities.image_encoding == .unsupported) return error.NotSupported;
    var rows: html.page_picture.Rows = try .init(picture, area, request.scale, request.device_scale, request.background, allocator);
    defer rows.deinit();
    const file = try platform.encodeImage(allocator, .from(request.mime_type), .{ .width = rows.width, .height = rows.height, .rows = &rows.source() }, request.quality);
    return file.slice();
}

/// How many pictures have been asked for of `browser`'s pages, for tests.
pub fn madeIn(browser: *Browser) u64 {
    return html.page_picture.madeIn(browser.scope);
}

/// `ofTraversable` into the file `path`. Debug builds: where its name ends with `.cdl` the display list that a picture is drawn from, for whoever repairs or measures what draws it
/// (src/picture/AGENTS.md).
pub fn writeTraversable(browser: *Browser, id: u64, path: []const u8, allocator: Allocator, request: Request) anyerror!void {
    if (builtin.mode == .debug and std.mem.endsWith(u8, path, ".cdl")) return writeList(browser, id, path, allocator, request);
    const file = try ofTraversable(browser, id, allocator, request);
    defer allocator.free(file);
    try platform.writeFileAtomic(.from(path), .from(file));
}

fn writeList(browser: *Browser, id: u64, path: []const u8, allocator: Allocator, request: Request) anyerror!void {
    const window = browser.traversableWindow(id) orelse return error.NoDocument;
    const area: platform.Rect = request.area orelse .{ .width = @floatFromInt(try interfaces.Window.get_innerWidth(window)), .height = @floatFromInt(try interfaces.Window.get_innerHeight(window)) };
    var picture = (try html.page_picture.of(try interfaces.Window.get_document(window), area, allocator)) orelse return error.NoDocument;
    defer picture.deinit();
    var out: std.Io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    try platform.display_list.file.write(&picture.list.list, &out.writer);
    try platform.writeFileAtomic(.from(path), .from(out.written()));
}
