//! What Playwright's and Puppeteer's calls come to on a page, and on a page in a
//! frame, beside Chrome (GitHub #1000).
//!
//! A step is one call of theirs - `locator.fill()`, `locator.dragTo()`,
//! `page.mouse.wheel()` - and sends the commands that the library sends for it
//! (packages/playwright-core/src/server/chromium, packages/puppeteer-core/src/cdp,
//! December 2026). Each runs on a page of its own, fixtures/client-calls.html, and
//! comes to a line: the events that the page heard, in order, with their places;
//! what the page holds then; what the client heard beside the answers; and the
//! commands that failed. A command that answers with success proves nothing: eleven
//! faults that this list found answered so, and only the page could tell.
//!
//! - fixtures/client-calls-chrome160.txt has the lines of Chrome for Testing
//!   160.0.8195.19, headless. Crane's are to be the same.
//! - fixtures/client-calls-differences.txt has those that are not, each with its
//!   issue's number and Crane's line. The list only gets shorter: a step that comes
//!   to Chrome's line has to leave it, and one that comes to a third line fails. A
//!   few are `kept`, where Crane is to differ, each with the reason.
//!
//! RECORDING the first file: run Chrome for Testing with
//! `--headless=new --remote-debugging-port=<port> --user-data-dir=<empty dir> about:blank`
//! and this test with CRANE_CDP_TRACE_CHROME_PORT=<port> and CRANE_CDP_TRACE_OUT=<file>:
//! it drives that Chrome instead, and writes its lines to the file. Record it two or
//! three times: a line that is not the same each time says too much.
//! CRANE_CDP_TRACE_OUT alone writes Crane's.

const std = @import("std");
const testing = std.testing;
const Allocator = std.mem.Allocator;
const builtin = @import("builtin");
const give_up = @import("give_up");
const browser_mod = @import("browser");
const devtools = @import("devtools");
const cdp = @import("cdp_client.zig");
const events = @import("page_events.zig");
const LeakChecked = @import("root").poisoning.DebugAllocator(.{ .thread_safe = true });

const pages = [_]events.Page{
    .{ "/widgets", @embedFile("fixtures/client-calls.html"), "" },
    .{ "/framed", "<!doctype html><title>framed</title><style>* { margin: 0 } iframe { position: absolute; left: 20px; top: 30px; width: 700px; height: 400px; border: 3px solid }</style><iframe src=/widgets></iframe>", "" },
};

const chromes_lines = @embedFile("fixtures/client-calls-chrome160.txt");
const different_lines = @embedFile("fixtures/client-calls-differences.txt");

// ============================================================================
// The client
// ============================================================================

const Point = struct { x: f64, y: f64 };

/// Input.dispatchMouseEvent's and Input.dispatchKeyEvent's `modifiers`.
const Modifiers = struct {
    const shift = 8;
    /// The key of the shortcuts: Playwright's `ControlOrMeta`.
    const control = if (builtin.os.tag == .macos) 4 else 2;
};

const Key = struct { key: []const u8, code: []const u8, virtual: u32, text: ?[]const u8 = null };

/// The keys that the steps press by their name, as in the libraries' tables of keys.
const named_keys = [_]Key{
    .{ .key = "Enter", .code = "Enter", .virtual = 13, .text = "\r" },
    .{ .key = " ", .code = "Space", .virtual = 32, .text = " " },
    .{ .key = "Backspace", .code = "Backspace", .virtual = 8 },
    .{ .key = "Delete", .code = "Delete", .virtual = 46 },
    .{ .key = "Tab", .code = "Tab", .virtual = 9 },
    .{ .key = "Escape", .code = "Escape", .virtual = 27 },
    .{ .key = "ArrowLeft", .code = "ArrowLeft", .virtual = 37 },
    .{ .key = "ArrowUp", .code = "ArrowUp", .virtual = 38 },
    .{ .key = "ArrowRight", .code = "ArrowRight", .virtual = 39 },
    .{ .key = "ArrowDown", .code = "ArrowDown", .virtual = 40 },
    .{ .key = "Home", .code = "Home", .virtual = 36 },
    .{ .key = "End", .code = "End", .virtual = 35 },
    .{ .key = "PageUp", .code = "PageUp", .virtual = 33 },
    .{ .key = "PageDown", .code = "PageDown", .virtual = 34 },
};

/// A client of one page target, on `where`'s page: it sends what the libraries send,
/// and keeps what it hears.
const Calls = struct {
    /// The step's own memory.
    arena: Allocator,
    client: *cdp.Client,
    where: Where,
    /// The page's origin.
    origin: []const u8,
    next_id: i64 = 1,
    /// The browser is Chrome, which is being recorded.
    of_chrome: bool,
    /// The file that the client sets, by its path.
    file: []const u8,
    /// What the client heard beside the answers: a dialog, a drag, a file chooser.
    heard: std.ArrayList(u8) = .empty,
    /// The commands that failed, each with the browser's words.
    failures: std.ArrayList(u8) = .empty,
    /// The data of the drag that was intercepted.
    dragged: ?std.json.Value = null,
    /// How many load events the client has heard: one may come before the answer of the
    /// command that it is of.
    loads: u32 = 0,

    const Where = enum {
        page,
        frame,

        /// The window of the page, as an expression in the tab's own page.
        fn window(self: Where) []const u8 {
            return if (self == .page) "window" else "frames[0]";
        }
    };

    // The connection ---------------------------------------------------------

    /// `method`'s result; null when it failed, which the step's line says.
    fn send(self: *Calls, method: []const u8, params: anytype) !?std.json.Value {
        const message = try self.ask(method, params);
        if (cdp.at(message, "error")) |_| {
            try self.fails(method, cdp.stringAt(message, "error.message") orelse "?");
            return null;
        }
        return cdp.at(message, "result") orelse .null;
    }

    /// The whole answer of `method`, an error among them.
    fn ask(self: *Calls, method: []const u8, params: anytype) !std.json.Value {
        const id = self.next_id;
        self.next_id += 1;
        // An empty literal is a tuple, whose JSON is an array.
        const none = comptime @typeInfo(@TypeOf(params)).@"struct".field_names.len == 0;
        const text = if (none) "{}" else try std.fmt.allocPrint(self.arena, "{f}", .{std.json.fmt(params, .{ .emit_null_optional_fields = false })});
        try self.client.sendText(try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"method\":\"{s}\",\"params\":{s}}}", .{ id, method, text }));
        while (true) {
            const message = try self.next();
            if (cdp.at(message, "id")) |answered| if (answered == .integer and answered.integer == id) return message;
        }
    }

    fn fails(self: *Calls, method: []const u8, words: []const u8) !void {
        const line = try std.fmt.allocPrint(self.arena, "{s}: {s}", .{ method, words });
        if (std.mem.indexOf(u8, self.failures.items, line) != null) return;
        if (self.failures.items.len > 0) try self.failures.appendSlice(self.arena, "; ");
        try self.failures.appendSlice(self.arena, line);
    }

    /// The next message; an event that the libraries answer is answered.
    fn next(self: *Calls) !std.json.Value {
        const text = (try self.client.receive()) orelse return error.ConnectionClosed;
        defer self.client.allocator.free(text);
        const message = try devtools.json_rpc.parseValue(self.arena, try self.arena.dupe(u8, text));
        const method = cdp.stringAt(message, "method") orelse return message;
        if (std.mem.eql(u8, method, "Page.javascriptDialogOpening")) {
            try self.hears("dialog {s} {s}", .{ cdp.stringAt(message, "params.type") orelse "?", cdp.stringAt(message, "params.message") orelse "?" });
            // Its answer is nobody's: the command that opened it waits.
            const id = self.next_id;
            self.next_id += 1;
            try self.client.sendText(try std.fmt.allocPrint(self.arena, "{{\"id\":{d},\"method\":\"Page.handleJavaScriptDialog\",\"params\":{{\"accept\":true}}}}", .{id}));
        } else if (std.mem.eql(u8, method, "Input.dragIntercepted")) {
            self.dragged = cdp.at(message, "params.data");
            try self.hears("drag intercepted", .{});
        } else if (std.mem.eql(u8, method, "Page.loadEventFired")) {
            self.loads += 1;
        } else if (std.mem.eql(u8, method, "Page.fileChooserOpened")) {
            try self.hears("file chooser {s}", .{cdp.stringAt(message, "params.mode") orelse "?"});
        }
        return message;
    }

    fn hears(self: *Calls, comptime form: []const u8, args: anytype) !void {
        if (self.heard.items.len > 0) try self.heard.appendSlice(self.arena, "; ");
        try self.heard.print(self.arena, form, args);
    }

    // What runs in the page ----------------------------------------------------

    /// The value of `expression`, `w` being the page's window, as a string.
    fn script(self: *Calls, expression: []const u8) ![]const u8 {
        const answer = try self.send("Runtime.evaluate", .{ .expression = try self.wrapped(expression), .awaitPromise = true, .returnByValue = true }) orelse return "";
        if (cdp.stringAt(answer, "exceptionDetails.exception.description")) |thrown| {
            try self.fails(expression, thrown);
            return "";
        }
        return cdp.stringAt(answer, "result.value") orelse "";
    }

    fn wrapped(self: *Calls, expression: []const u8) ![]const u8 {
        return std.fmt.allocPrint(self.arena, "(async w => String(await ({s})))({s})", .{ expression, self.where.window() });
    }

    /// Wait until `expression` is `value`, in whatever page is there by then.
    fn until(self: *Calls, expression: []const u8, value: []const u8) !void {
        const waiting: give_up.Deadline = .default();
        while (waiting.on(expression)) {
            const message = try self.ask("Runtime.evaluate", .{ .expression = try self.wrapped(expression), .awaitPromise = true, .returnByValue = true });
            if (std.mem.eql(u8, cdp.stringAt(message, "result.result.value") orelse "", value)) return;
        }
        return error.NeverCame;
    }

    /// Until what the page does for the last command is done: a rendering update,
    /// and a task after it.
    fn settle(self: *Calls) !void {
        _ = try self.script("new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => setTimeout(() => setTimeout(done)))))");
        // A scroll of Chrome's is an animation of its compositor's.
        if (self.of_chrome) _ = try self.script("new Promise(done => setTimeout(done, 400))");
    }

    fn object(self: *Calls, id: []const u8) !?[]const u8 {
        const answer = try self.send("Runtime.evaluate", .{ .expression = try std.fmt.allocPrint(self.arena, "{s}.document.getElementById('{s}')", .{ self.where.window(), id }) }) orelse return null;
        return cdp.stringAt(answer, "result.objectId");
    }

    // The mouse ------------------------------------------------------------------

    /// Where the libraries press an element: the middle of its box, which
    /// Playwright asks the browser for.
    fn place(self: *Calls, id: []const u8) !Point {
        const answer = try self.send("DOM.getContentQuads", .{ .objectId = try self.object(id) orelse return error.NoElement }) orelse return error.NoQuads;
        const quad = (cdp.at(answer, "quads") orelse return error.NoQuads).array.items[0].array.items;
        var middle: Point = .{ .x = 0, .y = 0 };
        for (0..4) |i| {
            middle.x += number(quad[i * 2]) / 4;
            middle.y += number(quad[i * 2 + 1]) / 4;
        }
        return middle;
    }

    fn number(value: std.json.Value) f64 {
        return switch (value) {
            .integer => |n| @floatFromInt(n),
            .float => |n| n,
            else => 0,
        };
    }

    const Button = enum {
        left,
        right,
        middle,

        fn mask(self: Button) u32 {
            return switch (self) {
                .left => 1,
                .right => 2,
                .middle => 4,
            };
        }
    };

    fn move(self: *Calls, at: Point) !void {
        _ = try self.send("Input.dispatchMouseEvent", .{ .type = "mouseMoved", .button = "none", .buttons = 0, .x = at.x, .y = at.y, .modifiers = 0, .force = 0 });
    }

    fn down(self: *Calls, at: Point, button: Button, count: u32) !void {
        _ = try self.send("Input.dispatchMouseEvent", .{ .type = "mousePressed", .button = button, .buttons = button.mask(), .x = at.x, .y = at.y, .modifiers = 0, .clickCount = count, .force = 0.5 });
    }

    /// The pointer moves with the left button down.
    fn pull(self: *Calls, at: Point) !void {
        _ = try self.send("Input.dispatchMouseEvent", .{ .type = "mouseMoved", .button = "left", .buttons = 1, .x = at.x, .y = at.y, .modifiers = 0, .force = 0.5 });
    }

    fn up(self: *Calls, at: Point, button: Button, count: u32) !void {
        _ = try self.send("Input.dispatchMouseEvent", .{ .type = "mouseReleased", .button = button, .buttons = 0, .x = at.x, .y = at.y, .modifiers = 0, .clickCount = count });
    }

    fn click(self: *Calls, id: []const u8, button: Button, count: u32) !void {
        const at = try self.place(id);
        try self.move(at);
        for (1..count + 1) |n| {
            try self.down(at, button, @intCast(n));
            try self.up(at, button, @intCast(n));
        }
    }

    fn wheel(self: *Calls, id: []const u8, delta_y: f64) !void {
        const at = try self.place(id);
        try self.move(at);
        _ = try self.send("Input.dispatchMouseEvent", .{ .type = "mouseWheel", .x = at.x, .y = at.y, .modifiers = 0, .deltaX = 0, .deltaY = delta_y });
    }

    /// A finger of the client's, by its number: Playwright sends none.
    const Finger = struct { x: f64, y: f64, id: ?u32 = null, radiusX: ?f64 = null, radiusY: ?f64 = null, force: ?f64 = null };

    fn touch(self: *Calls, comptime kind: enum { touchStart, touchMove, touchEnd, touchCancel }, fingers: []const Finger) !void {
        _ = try self.send("Input.dispatchTouchEvent", .{ .type = @tagName(kind), .modifiers = 0, .touchPoints = fingers });
    }

    /// In a page of `newContext({ hasTouch: true })`.
    fn tap(self: *Calls, id: []const u8) !void {
        const at = try self.place(id);
        _ = try self.send("Emulation.setTouchEmulationEnabled", .{ .enabled = true });
        try self.touch(.touchStart, &.{.{ .x = at.x, .y = at.y }});
        try self.touch(.touchEnd, &.{});
        _ = try self.send("Emulation.setTouchEmulationEnabled", .{ .enabled = false });
    }

    const Drag = enum { dragEnter, dragOver, drop, dragCancel };

    fn drag(self: *Calls, comptime kind: Drag, at: Point, data: anytype) !void {
        _ = try self.send("Input.dispatchDragEvent", .{ .type = @tagName(kind), .x = at.x, .y = at.y, .data = data, .modifiers = 0 });
    }

    /// The mouse goes down on `from` and is pulled to `to`; what the client is told
    /// that it drags. Playwright asks for that while the mouse moves, Puppeteer once
    /// for a page.
    fn takeDrag(self: *Calls, from: Point, to: Point) !?std.json.Value {
        try self.move(from);
        try self.down(from, .left, 1);
        _ = try self.send("Input.setInterceptDrags", .{ .enabled = true });
        try self.pull(to);
        try self.settle();
        _ = try self.send("Input.setInterceptDrags", .{ .enabled = false });
        const data = self.dragged orelse return null;
        try self.hears("its data {f}", .{std.json.fmt(data, .{})});
        return data;
    }

    // The keyboard -----------------------------------------------------------------

    fn press(self: *Calls, key: []const u8, modifiers: u32) !void {
        const described: Key = for (named_keys) |named| {
            if (std.mem.eql(u8, named.key, key)) break named;
        } else .{ .key = key, .code = try std.fmt.allocPrint(self.arena, "Key{c}", .{std.ascii.toUpper(key[0])}), .virtual = std.ascii.toUpper(key[0]), .text = key };
        // A shortcut writes nothing.
        const text = if (modifiers & Modifiers.control != 0) null else described.text;
        _ = try self.send("Input.dispatchKeyEvent", .{ .type = if (text != null) "keyDown" else "rawKeyDown", .modifiers = modifiers, .windowsVirtualKeyCode = described.virtual, .code = described.code, .commands = [_][]const u8{}, .key = described.key, .text = text, .unmodifiedText = text, .autoRepeat = false, .location = 0, .isKeypad = false });
        _ = try self.send("Input.dispatchKeyEvent", .{ .type = "keyUp", .modifiers = modifiers, .key = described.key, .windowsVirtualKeyCode = described.virtual, .code = described.code, .location = 0, .isKeypad = false });
    }

    fn write(self: *Calls, text: []const u8) !void {
        for (0..text.len) |i| try self.press(text[i..][0..1], if (std.ascii.isUpper(text[i])) Modifiers.shift else 0);
    }

    /// The caret stands in `#id`, which holds `text`, at `at`.
    fn caretIn(self: *Calls, id: []const u8, text: []const u8, at: u32) !void {
        _ = try self.script(try std.fmt.allocPrint(self.arena, "(e => {{ e.value = {f}; e.focus(); e.setSelectionRange({d}, {d}) }})(w.document.getElementById('{s}'))", .{ std.json.fmt(text, .{}), at, at, id }));
        try self.forget();
    }

    fn focus(self: *Calls, id: []const u8) !void {
        _ = try self.script(try std.fmt.allocPrint(self.arena, "w.document.getElementById('{s}').focus()", .{id}));
        try self.forget();
    }

    /// Playwright's fill(): its script selects what the field holds, and the browser
    /// puts the text in its place.
    fn fill(self: *Calls, id: []const u8, text: []const u8) !void {
        _ = try self.script(try std.fmt.allocPrint(self.arena, "(e => {{ e.focus(); e.select() }})(w.document.getElementById('{s}'))", .{id}));
        if (text.len == 0) return self.press("Delete", 0);
        _ = try self.send("Input.insertText", .{ .text = text });
    }

    // A step -------------------------------------------------------------------------

    /// A new page, the pointer at its corner, and nothing that was heard so far.
    fn open(self: *Calls) !void {
        const path = if (self.where == .page) "/widgets" else "/framed";
        const url = try std.fmt.allocPrint(self.arena, "{s}{s}", .{ self.origin, path });
        try self.load("Page.navigate", .{ .url = url });
        try self.move(.{ .x = 1, .y = 1 });
        try self.forget();
    }

    /// Send `method`, and wait until the page that it loads has loaded.
    fn load(self: *Calls, method: []const u8, params: anytype) !void {
        const before = self.loads;
        _ = try self.send(method, params) orelse return error.LoadsNothing;
        const waiting: give_up.Deadline = .default();
        while (waiting.on("the load event")) {
            if (self.loads != before) return;
            _ = try self.ask("Page.getNavigationHistory", .{});
        }
        return error.NeverLoaded;
    }

    fn forget(self: *Calls) !void {
        try self.settle();
        _ = try self.script("w.said.length = 0");
    }

    /// What the page heard since: an event that comes twice in a row is one, for a
    /// browser sends as many of some as it finds time for. Those that a browser queues,
    /// or sends with its next frame, come when they come: they stand at the end, after
    /// "then".
    fn said(self: *Calls) ![]const u8 {
        try self.settle();
        return self.script(
            \\(all => {
            \\  const queued = l => /^(select|selectionchange|scroll) /.test(l);
            \\  const now = all.filter(l => !queued(l)).filter((x, i, a) => x !== a[i - 1]).join('; ');
            \\  const then = [...new Set(all.filter(queued))].sort().join(', ');
            \\  return now + (then ? (now ? '; ' : '') + 'then ' + then : '');
            \\})(w.said.splice(0))
        );
    }
};

// ============================================================================
// The steps
// ============================================================================

const Step = struct {
    /// The call, as the library's user writes it.
    call: []const u8,
    sends: *const fn (calls: *Calls) anyerror!void,
    /// What is asked of the page then, `w` being its window; with none, what `sends`
    /// has put into Calls.heard.
    shows: []const u8 = "''",
    /// Of the tab alone.
    page_only: bool = false,
};

fn element(comptime id: []const u8, comptime what: []const u8) []const u8 {
    return "w.document.getElementById('" ++ id ++ "')" ++ what;
}

const active = "w.document.activeElement.id";
const selection = "(e => JSON.stringify(e.value) + ' ' + e.selectionStart + '-' + e.selectionEnd)(w.document.activeElement)";

const steps = [_]Step{
    // The mouse.
    .{ .call = "locator.boundingBox()", .sends = &sends.boxes },
    .{ .call = "locator.hover()", .sends = &sends.hover, .shows = element("button", ".matches(':hover')") },
    .{ .call = "locator.hover(), of a menu that opens", .sends = &sends.hoverMenu, .shows = "w.getComputedStyle(" ++ element("sub", "") ++ ").display" },
    .{ .call = "locator.click()", .sends = &sends.click, .shows = active },
    .{ .call = "locator.dblclick()", .sends = &sends.doubleClick },
    .{ .call = "locator.click({ button: 'right' })", .sends = &sends.rightClick },
    .{ .call = "locator.click({ button: 'middle' })", .sends = &sends.middleClick },
    .{ .call = "locator.check()", .sends = &sends.check, .shows = element("check", ".checked") },
    .{ .call = "locator.click(), of a label", .sends = &sends.clickLabel, .shows = element("check", ".checked") },
    .{ .call = "locator.click(), of a summary", .sends = &sends.clickSummary, .shows = element("details", ".open") },
    .{ .call = "locator.click(), of a link to a place in the page", .sends = &sends.clickLink, .shows = "w.location.hash" },
    .{ .call = "locator.click(), of a button that sends a form", .sends = &sends.clickSend, .shows = active },
    .{ .call = "page.on('dialog')", .sends = &sends.clickAsks },
    .{ .call = "page.on('filechooser')", .sends = &sends.clickFile, .page_only = true },
    .{ .call = "locator.click(), of a slider", .sends = &sends.clickRange, .shows = element("range", ".value") },
    .{ .call = "locator.click(), far down the page", .sends = &sends.clickFar, .shows = "w.scrollY > 0" },
    .{ .call = "page.mouse.wheel(), over a box that scrolls", .sends = &sends.wheelBox, .shows = element("scroller", ".scrollTop") },
    .{ .call = "page.mouse.wheel(), over the page", .sends = &sends.wheelPage, .shows = "w.scrollY" },
    .{ .call = "page.mouse.down(), move() and up(), over what can be dragged", .sends = &sends.dragByMouse },
    .{ .call = "locator.dragTo()", .sends = &sends.dragTo },
    .{ .call = "page.keyboard.press('Escape'), in a drag", .sends = &sends.dragAndEscape },
    .{ .call = "elementHandle.dragAndDrop(), of Puppeteer", .sends = &sends.dragAndDrop },
    .{ .call = "Input.dispatchDragEvent, with a file", .sends = &sends.dropFile },
    .{ .call = "Input.dispatchDragEvent, with a file, on a file input", .sends = &sends.dropFileOnInput, .shows = element("file", ".files.length") },
    .{ .call = "Input.dispatchDragEvent, with text, on a field", .sends = &sends.dropText, .shows = element("text", ".value") },
    .{ .call = "locator.tap()", .sends = &sends.tap, .shows = active },
    .{ .call = "page.touchscreen.touchStart(), of two fingers", .sends = &sends.twoFingers },
    .{ .call = "page.touchscreen.touchMove(), where nothing pans", .sends = &sends.swipePad },
    .{ .call = "page.touchscreen.touchMove(), over the page", .sends = &sends.swipePage, .shows = "w.scrollY > 0" },
    // The keyboard, in a field.
    .{ .call = "locator.pressSequentially('abC')", .sends = &sends.write, .shows = selection },
    .{ .call = "locator.fill()", .sends = &sends.fill, .shows = selection },
    .{ .call = "locator.fill(''), locator.clear()", .sends = &sends.clear, .shows = selection },
    .{ .call = "locator.press('Backspace')", .sends = &sends.backspace, .shows = selection },
    .{ .call = "locator.press('Delete')", .sends = &sends.delete, .shows = selection },
    .{ .call = "locator.press('ArrowLeft')", .sends = &sends.left, .shows = selection },
    .{ .call = "locator.press('Shift+ArrowLeft')", .sends = &sends.shiftLeft, .shows = selection },
    .{ .call = "locator.press('ControlOrMeta+a')", .sends = &sends.selectAll, .shows = selection },
    .{ .call = "locator.press('Home')", .sends = &sends.home, .shows = selection },
    .{ .call = "locator.press('End')", .sends = &sends.end, .shows = selection },
    .{ .call = "locator.press('Shift+Home')", .sends = &sends.shiftHome, .shows = selection },
    .{ .call = "locator.press('ArrowUp')", .sends = &sends.arrowUp, .shows = selection },
    .{ .call = "locator.press('ArrowUp'), in a text area", .sends = &sends.arrowUpInArea, .shows = selection },
    .{ .call = "locator.press('ArrowDown'), in a text area", .sends = &sends.arrowDownInArea, .shows = selection },
    .{ .call = "locator.press('Enter'), in a text area", .sends = &sends.enterInArea, .shows = selection },
    .{ .call = "locator.press('Enter'), in a form's field", .sends = &sends.enterInForm },
    .{ .call = "locator.press('Tab')", .sends = &sends.tab, .shows = active },
    .{ .call = "locator.press('Shift+Tab')", .sends = &sends.shiftTab, .shows = active },
    .{ .call = "locator.pressSequentially(), in what can be edited", .sends = &sends.writeInHost, .shows = element("edit", ".innerHTML") },
    .{ .call = "page.keyboard.insertText(), in what can be edited", .sends = &sends.insertInHost, .shows = element("edit", ".innerHTML") },
    // The keyboard, elsewhere.
    .{ .call = "locator.press('Space'), on a checkbox", .sends = &sends.spaceOnCheck, .shows = element("check", ".checked") },
    .{ .call = "locator.press('Enter'), on a button", .sends = &sends.enterOnButton },
    .{ .call = "locator.press('ArrowDown'), on a select", .sends = &sends.downOnSelect, .shows = element("select", ".value") },
    .{ .call = "locator.press('ArrowRight'), on a slider", .sends = &sends.rightOnRange, .shows = element("range", ".value") },
    .{ .call = "page.keyboard.press('PageDown')", .sends = &sends.pageDown, .shows = "w.scrollY > 0" },
    .{ .call = "page.keyboard.press('Space')", .sends = &sends.space, .shows = "w.scrollY > 0" },
    .{ .call = "page.keyboard.press('End')", .sends = &sends.endOfPage, .shows = "w.scrollY > 1000" },
    // The rest.
    .{ .call = "locator.setInputFiles()", .sends = &sends.setFiles, .shows = "(f => f ? f.name + ' ' + f.size : 'none')(" ++ element("file", ".files[0]") ++ ")" },
    .{ .call = "locator.scrollIntoViewIfNeeded()", .sends = &sends.scrollTo, .shows = "(r => r.top >= 0 && r.bottom <= w.innerHeight)(" ++ element("far", ".getBoundingClientRect()") ++ ")" },
    .{ .call = "page.reload()", .sends = &sends.reload, .shows = "w.performance.getEntriesByType('navigation')[0].type", .page_only = true },
    .{ .call = "page.goBack()", .sends = &sends.goBack, .shows = "w.location.pathname", .page_only = true },
};

/// What each step sends.
const sends = struct {
    fn boxes(c: *Calls) !void {
        const id = try c.object("button") orelse return error.NoElement;
        if (try c.send("DOM.getContentQuads", .{ .objectId = id })) |answer| try c.hears("quads {f}", .{std.json.fmt(cdp.at(answer, "quads"), .{})});
        if (try c.send("DOM.getBoxModel", .{ .objectId = id })) |answer| try c.hears("border {f}", .{std.json.fmt(cdp.at(answer, "model.border"), .{})});
    }
    fn hover(c: *Calls) !void {
        try c.move(try c.place("button"));
    }
    fn hoverMenu(c: *Calls) !void {
        try c.move(try c.place("menu"));
    }
    fn click(c: *Calls) !void {
        try c.click("button", .left, 1);
    }
    fn doubleClick(c: *Calls) !void {
        try c.click("button", .left, 2);
    }
    fn rightClick(c: *Calls) !void {
        try c.click("button", .right, 1);
    }
    fn middleClick(c: *Calls) !void {
        try c.click("button", .middle, 1);
    }
    fn check(c: *Calls) !void {
        try c.click("check", .left, 1);
    }
    fn clickLabel(c: *Calls) !void {
        try c.click("label", .left, 1);
    }
    fn clickSummary(c: *Calls) !void {
        try c.click("summary", .left, 1);
    }
    fn clickLink(c: *Calls) !void {
        try c.click("link", .left, 1);
    }
    fn clickSend(c: *Calls) !void {
        try c.click("send", .left, 1);
    }
    fn clickAsks(c: *Calls) !void {
        try c.click("asks", .left, 1);
    }
    fn clickFile(c: *Calls) !void {
        _ = try c.send("Page.setInterceptFileChooserDialog", .{ .enabled = true });
        try c.click("file", .left, 1);
        _ = try c.send("Page.setInterceptFileChooserDialog", .{ .enabled = false });
    }
    fn clickRange(c: *Calls) !void {
        try c.click("range", .left, 1);
    }
    fn clickFar(c: *Calls) !void {
        _ = try c.send("DOM.scrollIntoViewIfNeeded", .{ .objectId = try c.object("far") orelse return error.NoElement });
        try c.click("far", .left, 1);
    }
    fn wheelBox(c: *Calls) !void {
        try c.wheel("scroller", 50);
    }
    fn wheelPage(c: *Calls) !void {
        try c.wheel("label", 50);
    }
    fn dragByMouse(c: *Calls) !void {
        const from = try c.place("source");
        const to = try c.place("target");
        try c.move(from);
        try c.down(from, .left, 1);
        try c.pull(.{ .x = from.x + 5, .y = from.y + 5 });
        try c.pull(to);
        try c.settle();
        try c.up(to, .left, 1);
    }
    /// One move, and the mouse goes up.
    fn dragTo(c: *Calls) !void {
        const from = try c.place("source");
        const to = try c.place("target");
        const data = try c.takeDrag(from, to) orelse return c.up(to, .left, 1);
        try c.drag(.dragEnter, to, data);
        try c.drag(.drop, to, data);
    }
    fn dragAndEscape(c: *Calls) !void {
        const from = try c.place("source");
        const to = try c.place("target");
        const data = try c.takeDrag(from, to) orelse return error.NothingIntercepted;
        try c.drag(.dragEnter, to, data);
        try c.drag(.dragCancel, to, .{ .items = [_]u32{}, .dragOperationsMask = 0xFFFF });
        try c.up(to, .left, 1);
    }
    fn dragAndDrop(c: *Calls) !void {
        const from = try c.place("source");
        const to = try c.place("target");
        const data = try c.takeDrag(from, to) orelse return error.NothingIntercepted;
        try c.drag(.dragEnter, to, data);
        try c.drag(.dragOver, to, data);
        try c.drag(.drop, to, data);
        try c.up(to, .left, 1);
    }
    fn dropFrom(c: *Calls, id: []const u8, data: anytype) !void {
        const at = try c.place(id);
        try c.drag(.dragEnter, at, data);
        try c.drag(.dragOver, at, data);
        try c.drag(.drop, at, data);
    }
    fn dropFile(c: *Calls) !void {
        try dropFrom(c, "target", .{ .items = [_]u32{}, .files = [_][]const u8{c.file}, .dragOperationsMask = 1 });
    }
    fn dropFileOnInput(c: *Calls) !void {
        try dropFrom(c, "file", .{ .items = [_]u32{}, .files = [_][]const u8{c.file}, .dragOperationsMask = 1 });
    }
    fn dropText(c: *Calls) !void {
        const Item = struct { mimeType: []const u8, data: []const u8 };
        try dropFrom(c, "text", .{ .items = [_]Item{.{ .mimeType = "text/plain", .data = "given" }}, .dragOperationsMask = 1 });
    }
    fn tap(c: *Calls) !void {
        try c.tap("touch");
    }
    /// Puppeteer sends a force and a size of a half, and names the finger that lifts.
    fn finger(at: Point, id: u32) Calls.Finger {
        return .{ .x = at.x, .y = at.y, .id = id, .radiusX = 0.5, .radiusY = 0.5, .force = 0.5 };
    }
    fn twoFingers(c: *Calls) !void {
        const one = try c.place("touch");
        const two = try c.place("menu");
        try c.touch(.touchStart, &.{finger(one, 1)});
        try c.touch(.touchStart, &.{finger(two, 2)});
        try c.touch(.touchEnd, &.{finger(two, 2)});
        try c.touch(.touchEnd, &.{finger(one, 1)});
    }
    fn swipe(c: *Calls, id: []const u8, by: Point) !void {
        const from = try c.place(id);
        try c.touch(.touchStart, &.{finger(from, 1)});
        for (1..5) |n| {
            const part: f64 = @floatFromInt(n);
            try c.touch(.touchMove, &.{finger(.{ .x = from.x + by.x * part, .y = from.y + by.y * part }, 1)});
            try c.settle();
        }
        try c.touch(.touchEnd, &.{finger(.{ .x = from.x + by.x * 4, .y = from.y + by.y * 4 }, 1)});
    }
    fn swipePad(c: *Calls) !void {
        try swipe(c, "pad", .{ .x = 10, .y = 0 });
    }
    fn swipePage(c: *Calls) !void {
        try swipe(c, "label", .{ .x = 0, .y = -30 });
    }
    fn write(c: *Calls) !void {
        try c.focus("text");
        try c.write("abC");
    }
    fn fill(c: *Calls) !void {
        try c.caretIn("text", "before", 0);
        try c.fill("text", "filled");
    }
    fn clear(c: *Calls) !void {
        try c.caretIn("text", "before", 0);
        try c.fill("text", "");
    }
    /// `key` in the field, which holds "hello world", with the caret at 5.
    fn inField(c: *Calls, key: []const u8, modifiers: u32) !void {
        try c.caretIn("text", "hello world", 5);
        try c.press(key, modifiers);
    }
    fn backspace(c: *Calls) !void {
        try inField(c, "Backspace", 0);
    }
    fn delete(c: *Calls) !void {
        try inField(c, "Delete", 0);
    }
    fn left(c: *Calls) !void {
        try inField(c, "ArrowLeft", 0);
    }
    fn shiftLeft(c: *Calls) !void {
        try inField(c, "ArrowLeft", Modifiers.shift);
    }
    fn selectAll(c: *Calls) !void {
        try inField(c, "a", Modifiers.control);
    }
    fn home(c: *Calls) !void {
        try inField(c, "Home", 0);
    }
    fn end(c: *Calls) !void {
        try inField(c, "End", 0);
    }
    fn shiftHome(c: *Calls) !void {
        try inField(c, "Home", Modifiers.shift);
    }
    fn arrowUp(c: *Calls) !void {
        try inField(c, "ArrowUp", 0);
    }
    fn arrowUpInArea(c: *Calls) !void {
        try c.caretIn("area", "one\ntwo", 6);
        try c.press("ArrowUp", 0);
    }
    fn arrowDownInArea(c: *Calls) !void {
        try c.caretIn("area", "one\ntwo", 1);
        try c.press("ArrowDown", 0);
    }
    fn enterInArea(c: *Calls) !void {
        try c.caretIn("area", "ab", 1);
        try c.press("Enter", 0);
    }
    fn enterInForm(c: *Calls) !void {
        try c.focus("sends");
        try c.write("a");
        try c.press("Enter", 0);
    }
    fn tab(c: *Calls) !void {
        try c.caretIn("text", "", 0);
        try c.write("a");
        try c.press("Tab", 0);
    }
    fn shiftTab(c: *Calls) !void {
        try c.caretIn("area", "", 0);
        try c.press("Tab", Modifiers.shift);
    }
    fn writeInHost(c: *Calls) !void {
        try c.click("edit", .left, 1);
        try c.write("ab");
    }
    fn insertInHost(c: *Calls) !void {
        try c.focus("edit");
        _ = try c.send("Input.insertText", .{ .text = "text" });
    }
    fn spaceOnCheck(c: *Calls) !void {
        try c.focus("check");
        try c.press(" ", 0);
    }
    fn enterOnButton(c: *Calls) !void {
        try c.focus("button");
        try c.press("Enter", 0);
    }
    fn downOnSelect(c: *Calls) !void {
        try c.focus("select");
        try c.press("ArrowDown", 0);
    }
    fn rightOnRange(c: *Calls) !void {
        try c.focus("range");
        try c.press("ArrowRight", 0);
    }
    /// `key` with the focus nowhere in the page, but in it.
    fn inPage(c: *Calls, key: []const u8) !void {
        try c.focus("button");
        _ = try c.script(element("button", ".blur()"));
        try c.forget();
        try c.press(key, 0);
    }
    fn pageDown(c: *Calls) !void {
        try inPage(c, "PageDown");
    }
    fn space(c: *Calls) !void {
        try inPage(c, " ");
    }
    fn endOfPage(c: *Calls) !void {
        try inPage(c, "End");
    }
    fn setFiles(c: *Calls) !void {
        const id = try c.object("file") orelse return error.NoElement;
        _ = try c.send("DOM.setFileInputFiles", .{ .objectId = id, .files = [_][]const u8{c.file} });
    }
    fn scrollTo(c: *Calls) !void {
        _ = try c.send("DOM.scrollIntoViewIfNeeded", .{ .objectId = try c.object("far") orelse return error.NoElement });
    }
    fn reload(c: *Calls) !void {
        try c.load("Page.reload", .{});
    }
    fn goBack(c: *Calls) !void {
        try c.load("Page.navigate", .{ .url = try std.fmt.allocPrint(c.arena, "{s}/framed", .{c.origin}) });
        const history = try c.send("Page.getNavigationHistory", .{}) orelse return;
        const at: usize = @intCast(cdp.at(history, "currentIndex").?.integer);
        const entry = cdp.at(history, "entries").?.array.items[at - 1];
        _ = try c.send("Page.navigateToHistoryEntry", .{ .entryId = entry.object.get("id").?.integer });
        // A page of the back/forward cache has loaded long ago.
        try c.until("w.location.pathname + ' ' + w.document.readyState", "/widgets complete");
    }
};

// ============================================================================
// The lines
// ============================================================================

/// What `step` comes to: `<events> | shows <value> | client <what it heard> | fails
/// <the commands>`, each but the first only when there is something to say.
fn lineOf(step: Step, calls: *Calls) ![]const u8 {
    try calls.open();
    step.sends(calls) catch |err| try calls.fails("the client", @errorName(err));
    const said = try calls.said();
    var line: std.ArrayList(u8) = .empty;
    try line.appendSlice(calls.arena, if (said.len == 0) "nothing" else said);
    const shows = try calls.script(step.shows);
    if (shows.len > 0) try line.print(calls.arena, " | shows {s}", .{shows});
    if (calls.heard.items.len > 0) try line.print(calls.arena, " | client {s}", .{calls.heard.items});
    if (calls.failures.items.len > 0) try line.print(calls.arena, " | fails {s}", .{calls.failures.items});
    // A value of several lines is one here.
    return std.mem.replaceOwned(u8, calls.arena, line.items, "\n", " ");
}

/// Every step's line, in the page and in the frame, by `<call>` and `<call> | in a
/// frame`.
const Lines = std.StringArrayHashMapUnmanaged([]const u8);

const in_a_frame = " | in a frame";

fn nameOf(arena: Allocator, step: Step, where: Calls.Where) ![]const u8 {
    return if (where == .page) step.call else std.fmt.allocPrint(arena, "{s}" ++ in_a_frame, .{step.call});
}

/// Run every step against the page target of the DevTools server at `port`.
fn runSteps(arena: Allocator, port: u16, site: *events.Site, of_chrome: bool) !Lines {
    const allocator = testing.allocator;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    try tmp.dir.writeFile(testing.io, .{ .sub_path = "upload.txt", .data = "hello" });
    var buffer: [std.fs.max_path_bytes]u8 = undefined;
    const file = try arena.dupe(u8, buffer[0..try tmp.dir.realPathFile(testing.io, "upload.txt", &buffer)]);
    const client = try cdp.Client.openWebSocket(allocator, port, try pagePath(arena, port), null);
    defer client.close();
    if (client.upgrade_status != 101) return error.UpgradeRefused;
    const origin = try std.fmt.allocPrint(arena, "http://127.0.0.1:{d}", .{site.listener.port()});

    var lines: Lines = .empty;
    var next_id: i64 = 1;
    var own: std.heap.ArenaAllocator = .init(allocator);
    defer own.deinit();
    for ([_]Calls.Where{ .page, .frame }) |where| for (steps, 0..) |step, i| {
        if (step.page_only and where == .frame) continue;
        _ = own.reset(.retain_capacity);
        var calls: Calls = .{ .arena = own.allocator(), .client = client, .where = where, .origin = origin, .next_id = next_id, .of_chrome = of_chrome, .file = file };
        defer next_id = calls.next_id;
        if (where == .page and i == 0) {
            _ = try calls.send("Page.enable", .{}) orelse return error.NoPageDomain;
            _ = try calls.send("Emulation.setDeviceMetricsOverride", .{ .width = 1024, .height = 768, .deviceScaleFactor = 1, .mobile = false });
        }
        errdefer std.debug.print("{s}, in the {s}\n", .{ step.call, @tagName(where) });
        try lines.put(arena, try nameOf(arena, step, where), try arena.dupe(u8, try lineOf(step, &calls)));
    };
    return lines;
}

/// The page target's WebSocket path on a server at `port`, from /json/list.
fn pagePath(arena: Allocator, port: u16) ![]const u8 {
    const waiting: give_up.Deadline = .default();
    while (waiting.on("a page in /json/list")) {
        var list = try cdp.httpGet(testing.allocator, port, "/json/list", &.{"Host: 127.0.0.1"});
        defer list.deinit();
        const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena, try arena.dupe(u8, list.body), .{}) catch continue;
        for (parsed.array.items) |entry| {
            if (std.mem.eql(u8, entry.object.get("type").?.string, "page")) return std.fmt.allocPrint(arena, "/devtools/page/{s}", .{entry.object.get("id").?.string});
        }
    }
    return error.NoPage;
}

/// The lines of a file of theirs: `<call> | <line>`, and `<call> | in a frame |
/// <line>` where it is another in the frame. A line of `#` is the reader's. Those of
/// the differences begin with what owns them: an issue's number, or `kept` for one
/// that is not to go, under a line that says why.
fn parse(arena: Allocator, text: []const u8, into: *Lines, issues: ?*Lines) !void {
    var all = std.mem.tokenizeScalar(u8, text, '\n');
    var said_why = false;
    while (all.next()) |whole| {
        var rest = whole;
        var issue: []const u8 = "";
        const kept = std.mem.startsWith(u8, rest, "kept | ");
        if (issues != null and (kept or std.mem.startsWith(u8, rest, "#") and rest.len > 1 and std.ascii.isDigit(rest[1]))) {
            if (kept and !said_why) {
                std.debug.print("no line before it says why: {s}\n", .{rest});
                return error.NoReason;
            }
            said_why = kept;
            const end = std.mem.indexOf(u8, rest, " | ") orelse return error.MalformedLine;
            issue = rest[0..end];
            rest = rest[end + 3 ..];
        } else if (std.mem.startsWith(u8, rest, "#")) {
            said_why = true;
            continue;
        }
        var name_len = std.mem.indexOf(u8, rest, " | ") orelse return error.MalformedLine;
        if (std.mem.startsWith(u8, rest[name_len..], in_a_frame)) name_len += in_a_frame.len;
        const name = rest[0..name_len];
        const line = rest[name_len + 3 ..];
        if (try into.fetchPut(arena, name, line) != null) {
            std.debug.print("two lines for {s}\n", .{name});
            return error.TwoLines;
        }
        if (issues) |of| {
            if (issue.len == 0) {
                std.debug.print("no issue for {s}\n", .{name});
                return error.NoIssue;
            }
            try of.put(arena, name, issue);
        }
    }
}

/// `lines` as fixtures/client-calls-chrome160.txt has them.
fn print(allocator: Allocator, lines: *const Lines) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(allocator);
    for (lines.keys(), lines.values()) |name, line| {
        if (std.mem.endsWith(u8, name, in_a_frame)) {
            if (lines.get(name[0 .. name.len - in_a_frame.len])) |same| if (std.mem.eql(u8, same, line)) continue;
        }
        try out.print(allocator, "{s} | {s}\n", .{ name, line });
    }
    return out.toOwnedSlice(allocator);
}

/// The line that `lines` has for a step in the page or in the frame, whose own is left
/// out where it is the page's.
fn lookUp(lines: *const Lines, name: []const u8) ?[]const u8 {
    if (lines.get(name)) |line| return line;
    if (!std.mem.endsWith(u8, name, in_a_frame)) return null;
    return lines.get(name[0 .. name.len - in_a_frame.len]);
}

test "each call of Playwright's and Puppeteer's comes to what it comes to in Chrome, in a page and in a frame, but for those with an issue of their own" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const site = try events.Site.start(testing.allocator, &pages);
    defer site.stop();

    // Record mode: drive a Chrome instead and write its lines.
    if (std.c.getenv("CRANE_CDP_TRACE_CHROME_PORT")) |port_text| {
        const lines = try runSteps(arena, try std.fmt.parseInt(u16, std.mem.span(port_text), 10), site, true);
        return writeOut(arena, &lines);
    }

    var gpa: LeakChecked = .init;
    defer testing.expect(gpa.deinit() == .ok) catch @panic("leak");
    const lines = lines: {
        const allocator = gpa.allocator();
        const host = try browser_mod.BrowserHost.start(allocator, .{});
        defer host.stop();
        _ = try host.createTab(.{});
        const server = try devtools.Server.start(allocator, .{ .port = 0, .default_host = host });
        defer server.stop();
        break :lines try runSteps(arena, server.port, site, false);
    };
    if (std.c.getenv("CRANE_CDP_TRACE_OUT") != null) try writeOut(arena, &lines);

    var chromes: Lines = .empty;
    try parse(arena, chromes_lines, &chromes, null);
    var different: Lines = .empty;
    var issues: Lines = .empty;
    try parse(arena, different_lines, &different, &issues);

    var said: std.ArrayList(u8) = .empty;
    var used: std.StringHashMapUnmanaged(void) = .empty;
    var wrong: usize = 0;
    for (lines.keys(), lines.values()) |name, line| {
        const chromes_line = lookUp(&chromes, name) orelse {
            try said.print(arena, "\n{s}: Chrome's line is not recorded\n  Crane  {s}\n", .{ name, line });
            wrong += 1;
            continue;
        };
        const known = lookUp(&different, name);
        if (std.mem.eql(u8, line, chromes_line)) {
            // The page's own line may stand for the frame, where this is the same.
            if (!different.contains(name)) continue;
            try used.put(arena, name, {});
            try said.print(arena, "\n{s}: it comes to Chrome's line now. Take it out of client-calls-differences.txt, and look at {s}\n", .{ name, issues.get(name).? });
            wrong += 1;
            continue;
        }
        if (known) |cranes| {
            const listed = if (different.contains(name)) name else name[0 .. name.len - in_a_frame.len];
            try used.put(arena, listed, {});
            if (std.mem.eql(u8, line, cranes)) continue;
        }
        wrong += 1;
        const silent = std.mem.startsWith(u8, line, "nothing") and std.mem.indexOf(u8, line, " | fails ") == null and !std.mem.startsWith(u8, chromes_line, "nothing");
        try said.print(arena, "\n{s}{s}\n  Chrome {s}\n  Crane  {s}\n", .{ name, if (silent) ": every command answers with success, and nothing on the page changed" else "", chromes_line, line });
        if (known) |cranes| try said.print(arena, "  listed {s}\n", .{cranes});
    }
    for (different.keys()) |name| if (!used.contains(name)) {
        try said.print(arena, "\n{s}: client-calls-differences.txt has it, and no step is that or differs so\n", .{name});
        wrong += 1;
    };
    if (wrong == 0) return;
    std.debug.print("{d} calls do not come to what is written of them:\n{s}", .{ wrong, said.items });
    return error.NotAsWritten;
}

fn writeOut(arena: Allocator, lines: *const Lines) !void {
    const path = std.mem.span(std.c.getenv("CRANE_CDP_TRACE_OUT") orelse return error.NoOutPath);
    const file = try std.Io.Dir.cwd().createFile(testing.io, path, .{});
    defer file.close(testing.io);
    try file.writeStreamingAll(testing.io, try print(arena, lines));
}
