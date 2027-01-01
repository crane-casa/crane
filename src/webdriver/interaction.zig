//! The remote end's input commands, which dispatch over time: Perform
//! Actions and Release Actions (15.7-15.8), Element Click (12.5.1) and
//! Element Send Keys (12.5.3).
//!
//! A command reaches the page from outside it, as a task: its first step is
//! queued on the target window's event loop, so every task the page queued
//! before the command was sent has run when its steps start (Chrome's remote
//! end reaches the renderer through IPC, as a task; lane loop1 and
//! permissions/permissions-garbage-collect.https.html showed the order
//! matters). Each tick of actions is then an input task (TaskSource
//! .user_input: Chrome injects each event through the browser process into
//! the renderer's input queue, widget_input_handler_manager.cc), and the
//! next tick waits the tick's duration on a timer. The command answers once
//! the last tick's events are dispatched.
//!
//! Lifetimes: a run holds the elements it acts on weakly (html.user_input
//! .Weak); its queued task never owns it (`StartTask`), so a run ended by its
//! remote end leaves nothing a task or timer could reach.

const std = @import("std");
const sorting = @import("sorting");
const runtime = @import("runtime");
const engine = @import("engine");
const dom = @import("dom");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const html = @import("html");
const platform = @import("platform");
const keys = @import("keys.zig");
const input = @import("input.zig");
const remote_end = @import("remote_end.zig");

const Instance = runtime.Instance;
const RemoteEnd = remote_end.RemoteEnd;
const Completion = remote_end.Completion;
const Failure = input.Failure;
const Weak = input.Weak;
const user_input = html.user_input;
const focus = html.focus;
const form_associated = html.form_associated;
const invalid = input.invalid;
const out_of_memory = input.out_of_memory;

pub const Kind = enum { perform, release, click, clear, send_keys };

/// A command's queued step. It never owns the run: the run's end clears
/// `run` (`ActionsRun.cancelTask`), and the task frees only itself - when it
/// runs, or when its loop drops it unrun.
const StepTask = struct {
    allocator: std.mem.Allocator,
    run: ?*ActionsRun,
    /// A tick, queued as an input event's task: its events are dispatched
    /// when it runs.
    tick: bool = false,

    fn runTask(context: ?*anyopaque) void {
        const self: *StepTask = @ptrCast(@alignCast(context.?));
        const owner = self.run;
        const tick = self.tick;
        self.allocator.destroy(self);
        const run = owner orelse return;
        run.task = null;
        run.tick_queued = tick;
        ActionsRun.fire(run);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *StepTask = @ptrCast(@alignCast(context.?));
        if (self.run) |run| run.task = null;
        self.allocator.destroy(self);
    }
};

pub const ActionsRun = struct {
    remote: *RemoteEnd,
    completion: Completion,
    kind: Kind,
    /// The top-level browsing context whose input state the run uses, and
    /// the browsing context it dispatches in (the current ones at its start).
    top: u64,
    context: u64,
    loop: runtime.EventLoop,
    ticks: std.ArrayListUnmanaged(input.Tick) = .empty,
    next_tick: usize = 0,
    /// Which part of that tick is next (`input.Part`).
    next_part: u32 = 0,
    started: bool = false,
    /// Element Click's and Element Send Keys' element.
    element: ?Weak = null,
    /// Element Send Keys' text. OWNED.
    text: []u8 = &.{},
    /// Where key events go: the element's node document (Send Keys); null
    /// for the context's active document at each tick.
    key_document: ?Weak = null,
    /// The run's own input source (Element Click's pointer, Element Send
    /// Keys' keys), removed when it ends. OWNED.
    own_source: ?[]u8 = null,
    task: ?*StepTask = null,
    tick_queued: bool = false,
    timer: ?runtime.TimerInterface = null,
    timer_id: ?runtime.TimerId = null,
    /// The request's strict file interactability.
    strict: bool = false,
    /// What lies over the element of a click, for the client.
    said: [240]u8 = undefined,

    /// Start `kind` in the current browsing context: its first step is
    /// queued as a task. `parameters` is the request's JSON (read now).
    pub fn start(remote: *RemoteEnd, kind: Kind, element: ?*Instance, request: remote_end.Request, completion: Completion) void {
        const parameters = request.parameters;
        const context = remote.currentBrowsingContext() orelse return remote_end.failWith(completion, input.noSuchWindow());
        const top = remote.top orelse return remote_end.failWith(completion, input.noSuchWindow());
        const window: *Instance = @ptrCast(@alignCast(context.getActiveWindow() orelse return remote_end.failWith(completion, input.noSuchWindow())));
        const loop = window.ctx.getOptionalEventLoop() orelse return remote_end.failWith(completion, .{ .code = .unknown_error, .message = "the window has no event loop" });
        const allocator = remote.allocator;
        const self = allocator.create(ActionsRun) catch return remote_end.failWith(completion, out_of_memory);
        self.* = .{
            .remote = remote,
            .completion = completion,
            .kind = kind,
            .top = top,
            .context = context.id,
            .loop = loop,
            .element = if (element) |e| Weak.of(e) else null,
            .strict = request.strict_file_interactability,
            .timer = remote.timers(),
        };
        // What the request carries is read now, as the remote end steps
        // read their parameters before anything is dispatched.
        const failure: ?Failure = switch (kind) {
            // 15.7 step 5: "extract an action sequence".
            .perform => blk: {
                const state = remote.inputState(top) catch break :blk out_of_memory;
                state.beginActions();
                break :blk input.extractActionSequence(state, allocator, parameters, &self.ticks);
            },
            .release, .click, .clear => null,
            // 12.5.3 steps 1-2: "text" is a string.
            .send_keys => blk: {
                const text = switch (parameters) {
                    .object => |o| switch (o.get("text") orelse break :blk invalid("text is missing")) {
                        .string => |s| s,
                        else => break :blk invalid("text is not a string"),
                    },
                    else => break :blk invalid("the parameters are not an object"),
                };
                self.text = allocator.dupe(u8, text) catch break :blk out_of_memory;
                break :blk null;
            },
        };
        if (failure) |f| {
            self.free();
            return remote_end.failWith(completion, f);
        }
        remote.runs.append(allocator, self) catch {
            self.free();
            return remote_end.failWith(completion, out_of_memory);
        };
        if (!self.queueStep(false)) self.finish(.{ .code = .unknown_error, .message = "the window's event loop takes no task" });
    }

    /// Queue the next step as a task: the first as the remote end's own
    /// (TaskSource .internal), each tick as an input task (.user_input),
    /// which the loop orders by its input rule (src/browser/event_loop.zig
    /// `inputFirst`; lane loop1).
    fn queueStep(self: *ActionsRun, tick: bool) bool {
        const task = self.remote.allocator.create(StepTask) catch return false;
        task.* = .{ .allocator = self.remote.allocator, .run = self, .tick = tick };
        self.task = task;
        self.loop.queueTask(.{ .callback = StepTask.runTask, .context = task, .drop = StepTask.drop, .source = if (tick) .user_input else .internal });
        return true;
    }

    fn cancelTask(self: *ActionsRun) void {
        const task = self.task orelse return;
        self.task = null;
        task.run = null;
    }

    fn cancelTimer(self: *ActionsRun) void {
        const id = self.timer_id orelse return;
        self.timer_id = null;
        if (self.timer) |timer| _ = timer.clearTimeout(id);
    }

    fn arm(self: *ActionsRun, delay_ms: f64) bool {
        const timer = self.timer orelse return false;
        const ms = std.math.lossyCast(u64, @ceil(delay_ms));
        self.timer_id = timer.setTimeout(ms, &timerFired, self);
        return true;
    }

    fn timerFired(data: ?*anyopaque) void {
        const self: *ActionsRun = @ptrCast(@alignCast(data.?));
        self.timer_id = null;
        fire(self);
    }

    /// The run's next step, from its task or its timer.
    fn fire(self: *ActionsRun) void {
        if (!self.started) {
            self.started = true;
            if (self.startSteps()) |failure| return self.finish(failure);
        }
        if (self.next_tick < self.ticks.items.len) {
            // The tick's events are an input event's task.
            if (!self.tick_queued) {
                if (self.queueStep(true)) return;
            }
            self.tick_queued = false;
            const tick = &self.ticks.items[self.next_tick];
            const parts = tick.parts();
            if (self.dispatch(tick, .{ .at = self.next_part, .of = parts })) |failure| return self.finish(failure);
            // What takes time goes on in it, a task for each part.
            if (self.next_part < parts) {
                self.next_part += 1;
                if (self.arm(tick.motion() / @as(f64, @floatFromInt(parts)))) return;
            }
            self.next_part = 0;
            self.next_tick += 1;
            // "Wait until ... at least tick duration milliseconds have
            // passed", then the next tick - or the end - as a new task.
            if (self.arm(tick.duration() - tick.motion())) return;
        }
        self.finish(null);
    }

    fn dispatch(self: *ActionsRun, tick: *input.Tick, part: input.Part) ?Failure {
        const state = self.remote.inputState(self.top) catch return out_of_memory;
        const context = self.remote.openContextById(self.context) orelse return input.noSuchWindow();
        const document: ?*Instance = if (self.key_document) |weak| weak.get() else if (context.getActiveDocument()) |d| @ptrCast(@alignCast(d)) else null;
        return input.dispatchTick(.{
            .state = state,
            .document = document,
            .resolver = resolveOrigin,
            .resolver_context = self,
            .now_ns = if (self.remote.browser.event_loop) |loop| loop.nowNs() else 0,
            // Release Actions' undo actions are the cancel list itself.
            .record_undo = self.kind != .release,
        }, tick, part);
    }

    /// "Get a WebElement origin": the known element the reference names in
    /// the run's browsing context.
    fn resolveOrigin(context: *anyopaque, reference: []const u8) input.Resolved {
        const self: *ActionsRun = @ptrCast(@alignCast(context));
        return switch (self.remote.knownElementIn(reference, self.context)) {
            .node => |node| .{ .element = node },
            .failure => |f| .{ .failure = f },
        };
    }

    /// The command's own steps before its ticks, in its first task.
    fn startSteps(self: *ActionsRun) ?Failure {
        return switch (self.kind) {
            .perform => null,
            .release => self.startRelease(),
            .click => self.startElementClick(),
            .clear => self.startElementClear(),
            .send_keys => self.startElementSendKeys(),
        };
    }

    /// The run ends: its own source goes, Release Actions resets the input
    /// state, and the command answers.
    fn finish(self: *ActionsRun, failure: ?Failure) void {
        const remote = self.remote;
        const completion = self.completion;
        for (remote.runs.items, 0..) |item, i| {
            if (item != self) continue;
            _ = remote.runs.swapRemove(i);
            break;
        }
        if (self.own_source) |id| {
            if (remote.existingInputState(self.top)) |state| state.removeSource(id);
        }
        // 15.8 step 8: "reset the input state".
        if (self.kind == .release and failure == null) remote.resetInputState(self.top);
        // The failure's words may be the run's own: answer before freeing.
        if (failure) |f| remote_end.failWith(completion, f) else remote_end.succeedWith(completion, "null");
        self.free();
    }

    /// The remote end ends: the run stops, answered.
    pub fn cancel(self: *ActionsRun) void {
        const completion = self.completion;
        self.free();
        remote_end.failWith(completion, .{ .code = .unknown_error, .message = "the session ended" });
    }

    fn free(self: *ActionsRun) void {
        const allocator = self.remote.allocator;
        self.cancelTask();
        self.cancelTimer();
        input.freeTicks(allocator, &self.ticks);
        if (self.own_source) |id| allocator.free(id);
        allocator.free(self.text);
        allocator.destroy(self);
    }

    // ------------------------------------------------------------------------
    // Release Actions (15.8)
    // ------------------------------------------------------------------------

    /// Steps 6-7: the input cancel list, in reverse order, as one tick each
    /// ("dispatch actions" with the undo actions: each action its own tick,
    /// as the list is one action per tick).
    fn startRelease(self: *ActionsRun) ?Failure {
        const allocator = self.remote.allocator;
        const state = self.remote.existingInputState(self.top) orelse return null;
        // Each undo action moves out of the list into its tick, last first.
        while (state.cancel_list.pop()) |undo| {
            var action = undo;
            const tick = self.ticks.addOne(allocator) catch {
                action.deinit(allocator);
                return out_of_memory;
            };
            tick.* = .{};
            tick.actions.append(allocator, action) catch {
                action.deinit(allocator);
                return out_of_memory;
            };
        }
        return null;
    }

    // ------------------------------------------------------------------------
    // Element Click (12.5.1)
    // ------------------------------------------------------------------------

    fn startElementClick(self: *ActionsRun) ?Failure {
        const allocator = self.remote.allocator;
        // Step 3: "get a known element" - checked again now that the step
        // runs.
        const element = input.knownElement(self.element) orelse return input.staleElement();
        // Step 4: an input in the File Upload state: invalid argument.
        if (form_associated.isInput(element)) {
            var buffer: [16]u8 = undefined;
            if (std.mem.eql(u8, form_associated.inputType(element, &buffer), "file")) {
                return invalid("a file input cannot be clicked");
            }
        }
        // Step 5: "Scroll into view the element's container". That reads its
        // box: a browser updates style and layout first, and a style change
        // that script makes in the click's handlers transitions from the
        // style this read saw, as it does from the one a browser's driver
        // reads (fullscreen/rendering/fullscreen-css-transition.html).
        const is_option = form_associated.isElementNamed(element, "option");
        const container = if (is_option) selectOf(element) orelse element else element;
        const is_cut_off = isInView(container) != true and !scrollAsAUser(container, allocator);
        // Steps 6 and 7: its container is in view, and nothing is before it.
        if (keptFromAClick(container)) |why| return why;
        if (is_cut_off or isInView(container) == false) return .{ .code = .element_not_interactable, .message = "nobody can scroll the element into sight" };
        if (coverOf(container)) |cover| return .{ .code = .element_click_intercepted, .message = saidOf(cover, &self.said) };
        // Step 8, an option element: its container is what is clicked.
        if (is_option) return self.clickOption(element);
        // Step 8, otherwise: a pointer source of its own (8.3-8.5), then
        // pointerMove to the element, pointerDown and pointerUp with button
        // 0, as one list of actions (8.7-8.16) - every mouse source moves the
        // one mouse.
        const id = allocator.dupe(u8, "__element_click") catch return out_of_memory;
        self.own_source = id;
        const tick = self.ticks.addOne(allocator) catch return out_of_memory;
        tick.* = .{};
        const actions = [_]input.Action{
            .{ .source_type = .pointer, .source_id = &.{}, .subtype = .pointer_move, .origin = .{ .element = Weak.of(element) } },
            .{ .source_type = .pointer, .source_id = &.{}, .subtype = .pointer_down },
            .{ .source_type = .pointer, .source_id = &.{}, .subtype = .pointer_up },
        };
        for (actions) |action| {
            var copy = action;
            copy.source_id = allocator.dupe(u8, id) catch return out_of_memory;
            tick.actions.append(allocator, copy) catch {
                allocator.free(copy.source_id);
                return out_of_memory;
            };
        }
        return null;
    }

    /// Element Click step 8 for an option element.
    fn clickOption(self: *ActionsRun, option: *Instance) ?Failure {
        const state = self.remote.inputState(self.top) catch return out_of_memory;
        const modifiers = state.globalModifiers();
        // 8.1: "Let parent node be the element's container": its select.
        const container = selectOf(option) orelse return null;
        // 8.2-8.5: mouseOver, mouseMove and mouseDown at it, then the
        // focusing steps.
        var mouse: user_input.Pointer = .{};
        mouse.place(.{ .origin = Weak.of(container), .x = 0, .y = 0 });
        _ = user_input.fireMouseEvent(container, "mouseover", modifiers, 0, &mouse, 0, null);
        _ = user_input.fireMouseEvent(container, "mousemove", modifiers, 0, &mouse, 0, null);
        mouse.buttons = 1;
        _ = user_input.fireMouseEvent(container, "mousedown", modifiers, 0, &mouse, 1, null);
        mouse.buttons = 0;
        focus.focusingSteps(container, null, .click);
        // 8.6: "If element is not disabled": input, the selectedness, change.
        if (!(interfaces.HTMLOptionElement.get_disabled(option) catch true)) {
            form_associated.fireSimpleEvent(container, "input", .{ .bubbles = true, .composed = true }) catch {};
            const previous = interfaces.HTMLOptionElement.get_selected(option) catch false;
            const multiple = form_associated.isSelect(container) and (interfaces.HTMLSelectElement.get_multiple(container) catch false);
            interfaces.HTMLOptionElement.set_selected(option, if (multiple) !previous else true) catch {};
            if (!previous) form_associated.fireSimpleEvent(container, "change", .{ .bubbles = true }) catch {};
        }
        // 8.7-8.8: mouseUp and click at it.
        _ = user_input.fireMouseEvent(container, "mouseup", modifiers, 0, &mouse, 1, null);
        _ = user_input.fireMouseEvent(container, "click", modifiers, 0, &mouse, 1, null);
        return null;
    }

    // ------------------------------------------------------------------------
    // Element Clear (12.5.2)
    // ------------------------------------------------------------------------

    fn startElementClear(self: *ActionsRun) ?Failure {
        // Step 3.
        const element = input.knownElement(self.element) orelse return input.staleElement();
        // Step 4: "editable" is a form control that the user may write in, or what is edited as a page.
        const is_control = form_associated.isTextArea(element) or (form_associated.isInput(element) and hasValueToClear(element));
        const is_mutable = if (is_control)
            !form_associated.isDisabled(element) and !form_associated.hasAttribute(element, "readonly")
        else
            html.execcommand.isEditableTarget(element);
        if (!is_mutable) return .{ .code = .invalid_element_state, .message = "the element is not one that a user can write in" };
        // Step 5.
        scrollIntoView(element);
        // Steps 6-10: what is in view, or is not, is so at once.
        if (!isInReach(element)) return .{ .code = .element_not_interactable, .message = "no part of the element can be scrolled into view" };
        // Step 11.
        if (is_control) clearResettable(element) else clearEditable(element);
        return null;
    }

    // ------------------------------------------------------------------------
    // Element Send Keys (12.5.3)
    // ------------------------------------------------------------------------

    fn startElementSendKeys(self: *ActionsRun) ?Failure {
        const allocator = self.remote.allocator;
        // Step 5: "get a known element".
        const element = input.knownElement(self.element) orelse return input.staleElement();
        const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return input.staleElement();
        self.key_document = Weak.of(document);
        // Step 6: "Let file be true if element is input element in the file
        // upload state". With strict file interactability false (the
        // default), step 7 is skipped for it and step 8 selects the files.
        if (form_associated.isInput(element)) {
            var buffer: [16]u8 = undefined;
            if (std.mem.eql(u8, form_associated.inputType(element, &buffer), "file")) {
                // Step 7, "strict file interactability is true": as any other element, which is scrolled to and has the focus. Without it
                // nobody has been there, and the page hears of its files alone.
                if (self.strict) {
                    if (!focus.isFocusableArea(element)) return .{ .code = .element_not_interactable, .message = "a user could not reach the file input" };
                    scrollIntoView(element);
                    if (focus.currentlyFocusedArea(document) != element) focus.focusingSteps(element, null, .other);
                }
                return self.selectFiles(element);
            }
        }
        // Step 7.6: "If element is not keyboard-interactable": an element
        // with a focusable area, the body element, or the document element.
        const keyboard_interactable = focus.isFocusableArea(element) or
            element == (interfaces.Document.get_body(document) catch null) or
            element == (interfaces.Document.get_documentElement(document) catch null);
        if (!keyboard_interactable) return .{ .code = .element_not_interactable, .message = "the element cannot take keyboard input" };
        // Step 7.2: "Scroll into view the element".
        scrollIntoView(element);
        // Step 7.7: "If element is not the active element run the focusing
        // steps for the element." Step 8, otherwise: "If element does not
        // currently have focus", the caret goes to the end of its value.
        const was_focused = hasFocus(document, element);
        if (!was_focused) focus.focusingSteps(element, null, .other);
        if (!was_focused) moveCaretToEnd(element);
        if (takesAsWritten(element, self.text)) return null;
        // Steps 9-13: a new key source, and "dispatch actions for a string".
        const id = allocator.dupe(u8, "__element_send_keys") catch return out_of_memory;
        self.own_source = id;
        return self.dispatchActionsForString(id);
    }

    /// Element Send Keys step 8, "file is true": the files `text` names - on
    /// this host, as the WPT server's fs_path() substitution gives them -
    /// become `element`'s selected files.
    fn selectFiles(self: *ActionsRun, element: *Instance) ?Failure {
        const allocator = self.remote.allocator;
        // 8.1. "Let files be the result of splitting text on the newline
        // (\n) character."
        var paths: std.ArrayListUnmanaged([]const u8) = .empty;
        defer paths.deinit(allocator);
        var split = std.mem.splitScalar(u8, self.text, '\n');
        while (split.next()) |path| paths.append(allocator, path) catch return out_of_memory;
        // 8.2. "If files is of 0 length, return an error with error code
        // invalid argument."
        if (paths.items.len == 0) return invalid("no file was named");
        // 8.3-8.4. Without a multiple attribute, exactly one file.
        const multiple = interfaces.Element.call_hasAttribute(element, runtime.DOMString.initInterned("multiple")) catch false;
        if (!multiple and paths.items.len != 1) return invalid("the input takes one file");
        const realm = element.ctx;
        for (paths.items) |path| if (path.len == 0 or !std.fs.path.isAbsolute(path)) return invalid("a file path must be absolute");
        const list = (interfaces.HTMLInputElement.get_files(element) catch return out_of_memory) orelse
            return invalid("the input has no selected files list");
        // 8.5. "Verify that each file given by the user exists": before any is selected.
        const files = allocator.alloc(struct { *Instance, u64 }, paths.items.len) catch return out_of_memory;
        var made: usize = 0;
        defer {
            for (files[0..made]) |file| file[0].releaseIfUnwrapped(file[1]);
            allocator.free(files);
        }
        for (paths.items) |path| {
            const file = (html.file_selection.fileThereAt(realm, path) catch |err| return switch (err) {
                error.NotSupported => .{ .code = .unsupported_operation, .message = "this browser takes no files of the user's" },
                else => out_of_memory,
            }) orelse return invalid("a named file does not exist");
            files[made] = .{ file, runtime.SlabAllocator.generationOf(file) };
            made += 1;
        }
        // 8.6. "Complete implementation specific steps equivalent to setting
        // the selected files on the input element. If multiple is true files
        // are be appended to element's selected files." Each is the File of a
        // chooser: of the type of its name, and read when the page reads it.
        if (!multiple) dom.file_lists.clear(list) catch return .{ .code = .unknown_error, .message = "FileList is not installed" };
        for (files) |file| dom.file_lists.append(list, file[0]) catch return out_of_memory;
        // 8.7. "Fire these events in order on element: input, change" - as
        // the user agent's file selection does (HTML 4.10.5.1.18: input
        // bubbles and is composed, change bubbles).
        form_associated.fireSimpleEvent(element, "input", .{ .bubbles = true, .composed = true }) catch {};
        form_associated.fireSimpleEvent(element, "change", .{ .bubbles = true }) catch {};
        // 8.8. "Return success with data null."
        return null;
    }

    /// "Dispatch actions for a string", as ticks: the typeable characters as
    /// keyDown/keyUp pairs, Shift pressed around shifted ones, a modifier key
    /// held until the null key or the end.
    fn dispatchActionsForString(self: *ActionsRun, source_id: []const u8) ?Failure {
        const allocator = self.remote.allocator;
        var undo: std.ArrayListUnmanaged(u21) = .empty;
        defer undo.deinit(allocator);
        var shifted = false;
        var view = std.unicode.Utf8View.init(self.text) catch return invalid("keys is not valid UTF-8");
        var it = view.iterator();
        while (it.nextCodepoint()) |cp| {
            if (cp == 0xE000) {
                // The null key: release the modifiers held so far.
                if (shifted) {
                    if (self.keyTick(source_id, &.{.{ .up = 0xE008 }})) |f| return f;
                    shifted = false;
                }
                for (undo.items) |modifier| if (self.keyTick(source_id, &.{.{ .up = modifier }})) |f| return f;
                undo.clearRetainingCapacity();
            } else if (keys.isModifier(cp)) {
                if (self.keyTick(source_id, &.{.{ .down = cp }})) |f| return f;
                undo.append(allocator, cp) catch return out_of_memory;
            } else {
                // "Dispatch the events for a typeable string", a character
                // at a time (a character with no code is typed the same way:
                // Crane has no input method to compose it with).
                if (keys.isShifted(cp) and !shifted) {
                    if (self.keyTick(source_id, &.{.{ .down = 0xE008 }})) |f| return f;
                    shifted = true;
                } else if (!keys.isShifted(cp) and shifted) {
                    if (self.keyTick(source_id, &.{.{ .up = 0xE008 }})) |f| return f;
                    shifted = false;
                }
                if (self.keyTick(source_id, &.{ .{ .down = cp }, .{ .up = cp } })) |f| return f;
            }
        }
        if (shifted) {
            if (self.keyTick(source_id, &.{.{ .up = 0xE008 }})) |f| return f;
        }
        // "Clear the modifier key state": the undo actions, sorted by key.
        sorting.unstable(u21, undo.items, {}, std.sort.asc(u21));
        for (undo.items) |modifier| if (self.keyTick(source_id, &.{.{ .up = modifier }})) |f| return f;
        return null;
    }

    const KeyStep = union(enum) { down: u21, up: u21 };

    /// One "dispatch a list of actions": a tick of key actions.
    fn keyTick(self: *ActionsRun, source_id: []const u8, steps: []const KeyStep) ?Failure {
        const allocator = self.remote.allocator;
        const tick = self.ticks.addOne(allocator) catch return out_of_memory;
        tick.* = .{};
        for (steps) |step| {
            const cp = switch (step) {
                .down, .up => |c| c,
            };
            var buffer: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(cp, &buffer) catch return invalid("not a code point");
            const value = allocator.dupe(u8, buffer[0..len]) catch return out_of_memory;
            const id = allocator.dupe(u8, source_id) catch {
                allocator.free(value);
                return out_of_memory;
            };
            tick.actions.append(allocator, .{
                .source_type = .key,
                .source_id = id,
                .subtype = if (step == .down) .key_down else .key_up,
                .value = value,
            }) catch {
                allocator.free(value);
                allocator.free(id);
                return out_of_memory;
            };
        }
        return null;
    }
};

/// Whether `element` has the focus, or an editable part inside it has and with it the caret: text for the outer one goes where the caret
/// stands, as a person's keys do. (Chrome 160 and Firefox 162 give the outer one the focus and type behind all that it has:
/// docs/deviations.md.)
fn hasFocus(document: *Instance, element: *Instance) bool {
    const focused = focus.currentlyFocusedArea(document) orelse return false;
    if (focused == element) return true;
    return html.execcommand.isEditableTarget(element) and html.execcommand.isEditableTarget(focused) and (interfaces.Node.call_contains(element, focused) catch false);
}

/// Element Send Keys step 8: the caret at the end of the API value, for a
/// control whose selection applies. The control shows it there, as after a key
/// of its user's, for whom the client stands.
fn moveCaretToEnd(element: *Instance) void {
    if (form_associated.isTextArea(element)) {
        var value = interfaces.HTMLTextAreaElement.get_value(element) catch return;
        defer value.deinit(element.ctx.allocator);
        const end = form_associated.utf16Length(value.asSlice());
        interfaces.HTMLTextAreaElement.call_setSelectionRange(element, end, end, .notPassed()) catch {};
        html.field_caret.moved(element);
    } else if (form_associated.isInput(element)) {
        if ((interfaces.HTMLInputElement.get_selectionStart(element) catch null) == null) return;
        var value = interfaces.HTMLInputElement.get_value(element) catch return;
        defer value.deinit(element.ctx.allocator);
        const end = form_associated.utf16Length(value.asSlice());
        interfaces.HTMLInputElement.call_setSelectionRange(element, end, end, .notPassed()) catch {};
        html.field_caret.moved(element);
    } else if (html.execcommand.isEditableTarget(element)) {
        const selection = (interfaces.Document.call_getSelection((interfaces.Node.get_ownerDocument(element) catch null) orelse return) catch null) orelse return;
        const node, const offset = endOf(element) orelse return;
        interfaces.Selection.call_collapse(selection, node, .passed(offset)) catch {};
    }
}

/// The last child of `node`, but for a comment and the space that a page's source has between its tags.
fn lastSeen(node: *Instance) ?*Instance {
    var last = interfaces.Node.get_lastChild(node) catch return null;
    while (last) |child| : (last = interfaces.Node.get_previousSibling(child) catch null) {
        const kind = interfaces.Node.get_nodeType(child) catch return child;
        if (kind == interfaces.Node.get_COMMENT_NODE()) continue;
        if (kind != interfaces.Node.get_TEXT_NODE()) return child;
        var text = interfaces.CharacterData.get_data(child) catch return child;
        defer text.deinit(child.ctx.allocator);
        if (std.mem.trim(u8, text.asSlice(), &std.ascii.whitespace).len != 0) return child;
    }
    return interfaces.Node.get_lastChild(node) catch null;
}

/// Behind the last letter of `element`, an editable part of a page: in the last text of it, wherever that stands, as after a person's key End
/// and in Chrome 160 (Firefox 162 types behind the last element, outside of a bold word or a paragraph that ends the text). Behind what is no
/// text, but for a line break that an editor holds an empty line open with: the text is to come there.
fn endOf(element: *Instance) ?struct { *Instance, u32 } {
    var node = element;
    while (lastSeen(node)) |last| {
        const kind = interfaces.Node.get_nodeType(last) catch return null;
        if (kind == interfaces.Node.get_TEXT_NODE()) return .{ last, interfaces.CharacterData.get_length(last) catch return null };
        const is_open = kind == interfaces.Node.get_ELEMENT_NODE() and (interfaces.Node.get_firstChild(last) catch null) != null and html.execcommand.isEditableTarget(last);
        if (is_open) {
            node = last;
            continue;
        }
        var before: u32 = 0;
        var child = interfaces.Node.get_firstChild(node) catch return null;
        while (child) |each| : (child = interfaces.Node.get_nextSibling(each) catch return null) before += 1;
        // An empty paragraph takes the text itself.
        const is_empty_block = kind == interfaces.Node.get_ELEMENT_NODE() and (form_associated.isElementNamed(last, "p") or form_associated.isElementNamed(last, "div") or form_associated.isElementNamed(last, "li"));
        if (is_empty_block) return .{ last, 0 };
        return .{ node, if (form_associated.isElementNamed(last, "br")) before - 1 else before };
    }
    return .{ node, 0 };
}

/// Whether `text` is a value as `element`, an input for a day, a time or a color, has it, and is it now: a client writes `2000-01-31` into a
/// date field, as Firefox 162 takes it, and `#102030` into one of a color, as Chrome 160 does. Anything else is typed, a part of the field
/// after the other, as in Chrome.
fn takesAsWritten(element: *Instance, text: []const u8) bool {
    if (!form_associated.isInput(element) or text.len == 0) return false;
    const Written = enum { date, month, week, time, @"datetime-local", color };
    var buffer: [16]u8 = undefined;
    const kind = std.meta.stringToEnum(Written, form_associated.inputType(element, &buffer)) orelse return false;
    if (form_associated.isDisabled(element) or form_associated.hasAttribute(element, "readonly")) return false;
    const allocator = element.ctx.allocator;
    var before = interfaces.HTMLInputElement.get_value(element) catch return false;
    defer before.deinit(allocator);
    interfaces.HTMLInputElement.set_value(element, .initInterned(text)) catch return false;
    var now = interfaces.HTMLInputElement.get_value(element) catch return false;
    defer now.deinit(allocator);
    const is_taken = if (kind == .color) std.ascii.eqlIgnoreCase(now.asSlice(), text) else now.asSlice().len != 0;
    if (!is_taken) {
        interfaces.HTMLInputElement.set_value(element, .initInterned(before.asSlice())) catch {};
        return false;
    }
    if (!std.mem.eql(u8, before.asSlice(), now.asSlice())) {
        form_associated.fireSimpleEvent(element, "input", .{ .bubbles = true, .composed = true }) catch {};
        form_associated.fireSimpleEvent(element, "change", .{ .bubbles = true }) catch {};
    }
    return true;
}

/// "Scroll into view" (12.5) the `element`: nowhere, where some of it is in view already, in its frame and that in its page. A page that a
/// click would move under the pointer hears of a scroll that no person made.
///
/// What scrollIntoView returns is discarded. A promise of the ELEMENT's realm, it comes back OWNED, as every impl's result is: released here
/// (lane codegen1: dropped unreleased, its handle kept that realm for the life of the process).
fn scrollIntoView(element: *Instance) void {
    if (isInView(element) == true) return;
    const options: dictionaries.ScrollIntoViewOptions = .{ .base = .{ .behavior = ._instant_ }, .block = ._end_, .@"inline" = ._nearest_ };
    if (interfaces.Element.call_scrollIntoView(element, .passed(.{ .scroll_into_view_options = options }))) |result| {
        (engine.Owned{ .value = result }).release();
    } else |_| {}
}

/// "In view" (12.1): `element` "is a member of its own pointer-interactable paint tree, given the pretense that its pointer events are not disabled": it, or something in it, is found at its
/// middle, in its frame and that in the page, whatever lies over it. So what a panel cuts off is not in view, wherever that stands in the window (GitHub #2554). Null where nobody can say: with no
/// renderer, and for one without a size.
fn isInView(element: *Instance) ?bool {
    if (platform.capabilities.layout == .unsupported or !html.pointer_point.hasSize(element)) return null;
    const middle = html.pointer_point.centreOf(element) orelse return null;
    var current = element;
    while (true) {
        const document = html.pointer_point.ownerDocument(current) orelse return false;
        const width, const height = html.visible_area.viewportOf(document) orelse return false;
        const at = html.pointer_point.fromPage(document, middle);
        if (at.x < 0 or at.y < 0 or at.x >= width or at.y >= height) return false;
        const allocator = element.ctx.allocator;
        const found = html.layout_reads.hitTestOf(document, at.x, at.y, .all, .shown_in, allocator) catch return null;
        defer allocator.free(found);
        for (found) |one| {
            if (isWithin(one, current)) break;
        } else return false;
        current = focus.containerOf(document) orelse return true;
    }
}

/// Whether `element` is `around`, or is shown in it.
fn isWithin(element: *Instance, around: *Instance) bool {
    var at: ?*Instance = element;
    while (at) |one| : (at = form_associated.flatParentOf(one)) if (one == around) return true;
    return false;
}

/// `scrollIntoView` for a click: false, and nothing is scrolled, where a box would have to be that only a script can scroll (`overflow: hidden`): a slide of a row of pictures that waits for its turn, say, which
/// nobody could click. Chrome 159 says so too, and webdriver/tests/classic/element_click/interactability.py asks for it; Firefox 162 and Safari 27.3 do not pass that test. (The page itself goes
/// wherever it can: many a one is held so while a dialog is open.)
fn scrollAsAUser(element: *Instance, allocator: std.mem.Allocator) bool {
    const Held = struct { box: *Instance, left: f64, top: f64, is_across: bool, is_down: bool };
    var list: std.ArrayList(Held) = .empty;
    defer list.deinit(allocator);
    var at: ?*Instance = element;
    while (at) |one| : (at = form_associated.flatParentOf(one) orelse focus.containerOf(one)) {
        if (form_associated.isElementNamed(one, "html") or form_associated.isElementNamed(one, "body")) continue;
        const held = (dom.style.engine.computedStyle(one, null) catch continue) orelse continue;
        defer held.release();
        const is_across = held.style.keyword(.overflow_x) == .hidden;
        const is_down = held.style.keyword(.overflow_y) == .hidden;
        if (!is_across and !is_down) continue;
        list.append(allocator, .{ .box = one, .left = interfaces.Element.get_scrollLeft(one) catch 0, .top = interfaces.Element.get_scrollTop(one) catch 0, .is_across = is_across, .is_down = is_down }) catch break;
    }
    scrollIntoView(element);
    for (list.items) |held| {
        const left = interfaces.Element.get_scrollLeft(held.box) catch held.left;
        const top = interfaces.Element.get_scrollTop(held.box) catch held.top;
        if (!(held.is_across and left != held.left or held.is_down and top != held.top)) continue;
        for (list.items) |one| {
            interfaces.Element.set_scrollLeft(one.box, one.left) catch {};
            interfaces.Element.set_scrollTop(one.box, one.top) catch {};
        }
        return false;
    }
    return true;
}

/// The container of `option` (12.5.1): its select.
fn selectOf(option: *Instance) ?*Instance {
    const parent = form_associated.parentOf(option) orelse return null;
    return if (form_associated.isElementNamed(parent, "optgroup")) form_associated.parentOf(parent) else parent;
}

/// Element Click, steps 6 and 7: why nobody could click `element`, as far as that is certain without the page's layout. That is its style: not
/// rendered, not visible, not for a pointer; and by its box, one that is empty and has nothing in it, and one that is placed before the start of
/// the page, where no scrolling goes. (What lies over it: `coverOf`.)
fn keptFromAClick(element: *Instance) ?Failure {
    // An area is drawn by the picture that uses its map.
    if (form_associated.isElementNamed(element, "area")) return null;
    if (!(dom.style.engine.isBeingRenderedOrDelegating(element) catch return null)) return .{ .code = .element_not_interactable, .message = "the element is not displayed" };
    const held = (dom.style.engine.computedStyle(element, null) catch return null) orelse return null;
    defer held.release();
    if (held.style.keyword(.visibility) != .visible) return .{ .code = .element_not_interactable, .message = "the element is not visible" };
    // (It is in view, "given the pretense that its pointer events are not disabled", and what is there for a pointer is another element.)
    if (held.style.keyword(.pointer_events) == .none) return .{ .code = .element_click_intercepted, .message = "the element takes no pointer events" };
    if (isEmptyBox(element)) return .{ .code = .element_not_interactable, .message = "the element has no size" };
    if (!isInReach(element)) return .{ .code = .element_not_interactable, .message = "no part of the element can be scrolled into view" };
    return null;
}

/// What lies over the middle of `element` (12.5.1, step 7: "if element's container is obscured by another element"): it is "obscured if ... the first element from
/// [its paint tree] is not an inclusive descendant of itself", in what is shown of it, a shadow tree or a frame. The label of a control and what is in that count as
/// its own, for a click there is the control's; so does an area, for its picture. What takes no pointer events is not asked. (Nothing lies over an element
/// without a size: `input.elementTarget`.) Null where nothing says what is there.
fn coverOf(element: *Instance) ?*Instance {
    if (form_associated.isElementNamed(element, "area") or !html.pointer_point.hasSize(element)) return null;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return null;
    const hit = html.pointer_point.elementAt(focus.topLevelDocumentOf(document), html.pointer_point.centreOf(element) orelse return null) orelse return null;
    var above: ?*Instance = hit;
    while (above) |one| : (above = form_associated.flatParentOf(one) orelse focus.containerOf(one)) {
        if (one == element) return null;
        if (form_associated.isElementNamed(one, "label")) if (interfaces.HTMLLabelElement.get_control(one) catch null) |control| if (control == element) return null;
    }
    return hit;
}

/// "the element is under <div id="over" class="shade">", into `buffer`: as Chrome and Firefox name what has the click, so that who writes the test sees it.
fn saidOf(cover: *Instance, buffer: []u8) []const u8 {
    var writer: std.Io.Writer = .fixed(buffer);
    write: {
        writer.print("the element is under <{s}", .{(dom.element_data.of(cover) orelse break :write).localName()}) catch break :write;
        inline for (.{ "id", "class" }) |name| if (dom.image_maps.attribute(cover, name)) |value| if (value.len != 0) {
            var len = @min(value.len, 80);
            // (Whole letters.)
            while (len < value.len and len != 0 and value[len] & 0xC0 == 0x80) len -= 1;
            writer.print(" {s}=\"{s}\"", .{ name, value[0..len] }) catch break :write;
        };
        writer.writeAll(">") catch break :write;
    }
    return writer.buffered();
}

/// Whether `element` has nothing in it and a box without a width or a height.
fn isEmptyBox(element: *Instance) bool {
    if ((interfaces.Node.get_firstChild(element) catch return false) != null) return false;
    const rect = interfaces.Element.call_getBoundingClientRect(element) catch return false;
    const generation = runtime.SlabAllocator.generationOf(rect);
    defer rect.releaseIfUnwrapped(generation);
    return (interfaces.DOMRect.get_width(rect) catch return false) <= 0 or (interfaces.DOMRect.get_height(rect) catch return false) <= 0;
}

/// Whether some of `element` is where the page can be scrolled to, by the box that it has.
fn isInReach(element: *Instance) bool {
    const rect = interfaces.Element.call_getBoundingClientRect(element) catch return true;
    const generation = runtime.SlabAllocator.generationOf(rect);
    defer rect.releaseIfUnwrapped(generation);
    const window = interfaces.Document.get_defaultView((interfaces.Node.get_ownerDocument(element) catch null) orelse return true) catch return true;
    const width = interfaces.DOMRect.get_width(rect) catch return true;
    const height = interfaces.DOMRect.get_height(rect) catch return true;
    // (One without a box is nowhere, and is asked no more.)
    if (width <= 0 or height <= 0) return true;
    const right = width + (interfaces.DOMRect.get_x(rect) catch return true) + (interfaces.Window.get_scrollX(window orelse return true) catch 0);
    const bottom = height + (interfaces.DOMRect.get_y(rect) catch return true) + (interfaces.Window.get_scrollY(window.?) catch 0);
    return right > 0 and bottom > 0;
}

/// The input's types that a "mutable form control element" (12.5) may have.
fn hasValueToClear(element: *Instance) bool {
    const Kind_ = enum { text, search, url, tel, email, password, date, month, week, time, @"datetime-local", number, range, color, file };
    var buffer: [16]u8 = undefined;
    return std.meta.stringToEnum(Kind_, form_associated.inputType(element, &buffer)) != null;
}

/// "Clear a resettable element". The change event is every driver's (chromedriver's and safaridriver's
/// atom, Firefox's interaction.sys.mjs), as the web platform tests have it; the algorithm does not
/// name it.
fn clearResettable(element: *Instance) void {
    const allocator = element.ctx.allocator;
    const is_text_area = form_associated.isTextArea(element);
    // Steps 1 and 2. (A file input's value is empty where it has no file.)
    var value = (if (is_text_area) interfaces.HTMLTextAreaElement.get_value(element) else interfaces.HTMLInputElement.get_value(element)) catch return;
    const is_empty = value.asSlice().len == 0;
    value.deinit(allocator);
    if (is_empty and isValid(element, is_text_area)) return;
    // Step 3.
    focus.focusingSteps(element, null, .other);
    // Step 4.
    (if (is_text_area) interfaces.HTMLTextAreaElement.set_value(element, .initEmpty()) else interfaces.HTMLInputElement.set_value(element, .initEmpty())) catch {};
    form_associated.fireSimpleEvent(element, "change", .{ .bubbles = true }) catch {};
    // Step 5.
    focus.unfocusingSteps(element);
}

fn isValid(element: *Instance, is_text_area: bool) bool {
    const validity = (if (is_text_area) interfaces.HTMLTextAreaElement.get_validity(element) else interfaces.HTMLInputElement.get_validity(element)) catch return true;
    return interfaces.ValidityState.get_valid(validity) catch true;
}

/// "Clear a content editable element".
fn clearEditable(element: *Instance) void {
    // Step 1.
    if ((interfaces.Node.get_firstChild(element) catch null) == null) return;
    // Steps 2 to 4. (The empty string as innerHTML takes every child away, and so does textContent,
    // which no Trusted Types of the page's are asked about.)
    focus.focusingSteps(element, null, .other);
    interfaces.Node.set_textContent(element, .initEmpty()) catch {};
    focus.unfocusingSteps(element);
}
