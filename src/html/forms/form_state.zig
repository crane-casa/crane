//! What a page's form controls held when its user left it, and giving it back when he comes back to it: step 2 of "save persisted state" and of "restore
//! persisted state".
//!
//! Written from HTML 7.4.1 ("persisted user state") and 7.4.6.5, with 4.10.18.5 (disabled controls), 4.10.18.7 (the autofill field name), 4.13.7.3 (a custom
//! element's state) and the dirty flags of 4.10.5, 4.10.10 and 4.10.11. The standard leaves what is kept, and for which control, to the browser. What
//! Chrome 160, Firefox 162 and Safari 27.3 do was asked of them with pages (December 29, 2026); each choice here is for the user who comes back.
//!
//! **What is kept** is what a user, or a script, gave a control: a value whose dirty value flag is set, a checkedness whose dirty checkedness flag is, the
//! choice in a select that has a dirty option, and the state that a form-associated custom element told of itself (Chrome and Safari keep that too, Firefox
//! does not). A control that nobody touched has what the page gives it today: a page that ticks a box since then is right (Firefox; Chrome and Safari take
//! the tick away again). Never kept:
//!
//! - a password, also one that a "show" button has made plain text (Firefox; Chrome and Safari keep that one);
//! - a control whose autofill field name is "off", its own or its form's (all three; a control that says "on" in a form that says "off" is kept, as the
//!   standard has it: Safari; Chrome and Firefox keep none in such a form);
//! - a hidden input's value: it is its attribute, and nothing tells the server's hand from a script's. An old token in a new form is worse than none
//!   (Chrome; Firefox and Safari keep it);
//! - the files of a file input: what is kept would have to be the files themselves;
//! - what stands in a shadow tree, which is its component's affair (none of the three keeps it): 4.13.7.3 is its way to say what it held.
//!
//! **Which control it goes to**: the new document is another tree, made of another response. A control is known by what a page says of it (`Place`), in
//! three rounds, the surest sign first, and each control and each state has one part in one of them: the same ID, name and kind; else the same place among
//! those of its kind and name in the same form; else, alone in both documents with its name and kind, that name, wherever it stands now. So a control is
//! found when others were put before it, when its form went elsewhere or got another action, and when it left its form. The three browsers go by the place
//! alone: with one more of a name in front, each control has its neighbour's text, and one whose form changed has none.
//!
//! **Who gets it back**: no control that is disabled or read-only now (Chrome; Firefox and Safari give it back), and none that the user has already written
//! into in the new document. A value that the page's scripts gave it while it loaded gives way: theirs is the default, his is what he typed (Chrome;
//! Firefox and Safari keep the script's). No input or change event is fired (7.4.6.5, its last note), and `dir` is not kept: a user cannot set it in Crane.

const std = @import("std");
const Allocator = std.mem.Allocator;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const engine = @import("engine");
const dom = @import("dom");
const form_associated = @import("../form_associated.zig");
const autofill = @import("../autofill.zig");

const Instance = runtime.Instance;
const NodeBase = dom.NodeBase;
const saved_form_state = dom.saved_form_state;
const custom_elements = dom.custom_elements;
const log = std.log.scoped(.form_state);

/// "Save persisted state" step 2: the state of `document`'s controls as bytes that `allocator` owns; null when there is none.
pub fn save(allocator: Allocator, document: *Instance) Allocator.Error!?[]u8 {
    // Most pages are left as they came: nothing is made for them.
    var walk: Walk = .begin(document);
    while (walk.next()) |element| {
        if (isKept(element)) break;
    } else return null;

    var arena_state: std.heap.ArenaAllocator = .init(document.ctx.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendSlice(arena, version);
    for (try controlsOf(arena, document)) |control| {
        if (!isKept(control.element)) continue;
        const held = (heldBy(arena, control.element, control.place.kind) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => continue,
        }) orelse continue;
        try write(arena, &bytes, control.place);
        try write(arena, &bytes, held);
    }
    return if (bytes.items.len == version.len) null else try allocator.dupe(u8, bytes.items);
}

/// "Restore persisted state" step 2: once, for a document that a traversal gave a state, while it is fully active.
pub fn restoreAll(document: *Instance) void {
    if (!hasStates(document)) return;
    if (!dom.document_activity.fullyActive(document, runtime.SlabAllocator.generationOf(document))) return;
    // Its own no more before the first control has it: what follows can run script, which can end the document.
    const saved = saved_form_state.take(document) orelse return;
    defer saved.destroy();
    giveBack(document, saved.bytes) catch |err| log.warn("the controls did not get back all that they held: {}", .{err});
}

/// Whether `document` has a state that waits for its controls.
pub fn hasStates(document: *Instance) bool {
    return saved_form_state.of(document) != null;
}

/// For the document that a back/forward traversal made: `bytes`, its entry's persisted user state, are for its controls.
pub fn setStateForNewControls(document: *Instance, bytes: []const u8) void {
    saved_form_state.set(document, bytes) catch return;
    // Its parser says when the controls are there (`scheduleRestore`). One that no parser makes has them all.
    if (!isLoading(document)) scheduleRestore(document);
}

/// The document's parser has finished: its controls get their state in a task, if a traversal gave it one.
pub fn scheduleRestore(document: *Instance) void {
    if (!hasStates(document)) return;
    // Without a loop, or the memory for the task, they have it after the load event.
    const loop = document.ctx.getOptionalEventLoop() orelse return;
    const allocator = document.ctx.allocator;
    const task = allocator.create(RestoreTask) catch return;
    task.* = .{ .allocator = allocator, .document = document, .generation = runtime.SlabAllocator.generationOf(document) };
    loop.queueTask(.{ .callback = RestoreTask.run, .context = task, .drop = RestoreTask.drop, .document = @ptrCast(document), .document_generation = task.generation, .source = .dom_manipulation });
}

const RestoreTask = struct {
    allocator: Allocator,
    document: *Instance,
    generation: u64,

    fn run(context: ?*anyopaque) void {
        const self: *RestoreTask = @ptrCast(@alignCast(context orelse return));
        const document = self.document;
        const generation = self.generation;
        self.allocator.destroy(self);
        if (runtime.SlabAllocator.generationOf(document) != generation) return;
        // A parser came meanwhile (`document.open()`, or the document was made before its own): the end of that one is when.
        if (!isLoading(document)) restoreAll(document);
    }

    fn drop(context: ?*anyopaque) void {
        const self: *RestoreTask = @ptrCast(@alignCast(context orelse return));
        self.allocator.destroy(self);
    }
};

fn isLoading(document: *Instance) bool {
    return (interfaces.Document.get_readyState(document) catch return false) == ._loading_;
}

// ---------------------------------------------------------------------------
// Which controls there are, and what is said of each
// ---------------------------------------------------------------------------

/// What a control holds, as far as one kind can take what another held: a text for a telephone number or an address is a text.
const Kind = enum(u8) {
    text,
    number,
    range,
    date,
    month,
    week,
    time,
    local_date_time,
    color,
    checkbox,
    radio,
    textarea,
    select,
    select_many,
    custom,

    /// Null for what holds nothing, or nothing that is kept.
    fn of(element: *Instance) ?Kind {
        if (form_associated.isTextArea(element)) return .textarea;
        if (form_associated.isSelect(element)) return if (form_associated.hasAttribute(element, "multiple")) .select_many else .select;
        if (!form_associated.isInput(element)) return if (custom_elements.isFormAssociated(element)) .custom else null;
        const Of = struct { []const u8, ?Kind };
        const of_type: std.StaticStringMap(?Kind) = .initComptime([_]Of{
            .{ "text", .text },     .{ "search", .text }, .{ "tel", .text },    .{ "url", .text },                       .{ "email", .text },
            .{ "number", .number }, .{ "range", .range }, .{ "date", .date },   .{ "month", .month },                    .{ "week", .week },
            .{ "time", .time },     .{ "color", .color }, .{ "radio", .radio }, .{ "datetime-local", .local_date_time }, .{ "checkbox", .checkbox },
            .{ "password", null },  .{ "hidden", null },  .{ "file", null },    .{ "submit", null },                     .{ "image", null },
            .{ "reset", null },     .{ "button", null },
        });
        var buffer: [16]u8 = undefined;
        return of_type.get(form_associated.inputType(element, &buffer)) orelse null;
    }

    /// Whether `readonly` applies to it (4.10.5.3.3, 4.10.11).
    fn canBeReadOnly(self: Kind) bool {
        return switch (self) {
            .text, .number, .date, .month, .week, .time, .local_date_time, .textarea => true,
            .range, .color, .checkbox, .radio, .select, .select_many, .custom => false,
        };
    }
};

/// What a page says of a control that it says of the same one in its next document too. The texts are borrowed: from the elements while no script runs, or
/// from the kept bytes.
const Place = struct {
    kind: Kind,
    /// "" where it has none, or shares it with another control.
    id: []const u8,
    name: []const u8,
    /// Which of a name it is: a radio button's or a check box's value, and a custom element's local name.
    choice: []const u8,
    form: Form,
    /// How many of the same kind, name, choice and form come before it.
    nth: u32 = 0,
    /// No other control has its kind, name and choice, and it has a name.
    is_alone: bool = false,

    /// A round of the search, the surest sign first.
    const Round = enum { same_id, same_place, same_name };

    /// What two places have in common that `round` takes for one: no two of a document have the same. Null where the round is not for this one.
    fn sign(self: *const Place, round: Round) ?u64 {
        var hash: Hash = .of(round);
        hash.add(self.kind);
        hash.add(self.name);
        hash.add(self.choice);
        switch (round) {
            .same_id => if (self.id.len == 0) return null else hash.add(self.id),
            .same_place => {
                hash.add(self.form.told_by);
                hash.add(self.form.text);
                hash.add(self.form.nth);
                hash.add(self.nth);
            },
            .same_name => if (!self.is_alone) return null,
        }
        return hash.final();
    }
};

/// A control's form owner, by the best that a page says of it.
const Form = struct {
    told_by: enum(u8) { no_form, id, name, action } = .no_form,
    /// Its ID, else its name, else its action as far as the query or the fragment: what is behind them is often this visit's.
    text: []const u8 = "",
    /// How many forms with controls come before it of which the same is said.
    nth: u32 = 0,

    fn of(element: *Instance) Form {
        const id = attribute(element, "id");
        if (id.len > 0) return .{ .told_by = .id, .text = id };
        const name = attribute(element, "name");
        if (name.len > 0) return .{ .told_by = .name, .text = name };
        const action = attribute(element, "action");
        return .{ .told_by = .action, .text = action[0 .. std.mem.indexOfAny(u8, action, "?#") orelse action.len] };
    }
};

const Hash = struct {
    state: std.hash.Wyhash,

    fn of(seed: anytype) Hash {
        return .{ .state = .init(@backingInt(seed)) };
    }

    /// A text with its length, so that where one ends and the next begins is part of what is said.
    fn add(self: *Hash, value: anytype) void {
        switch (@typeInfo(@TypeOf(value))) {
            .pointer => {
                self.add(@as(u32, @truncate(value.len)));
                self.state.update(value);
            },
            .@"enum" => self.state.update(&.{@backingInt(value)}),
            else => self.state.update(std.mem.asBytes(&value)),
        }
    }

    fn final(self: *Hash) u64 {
        return self.state.final();
    }
};

const Control = struct {
    element: *Instance,
    place: Place,
    /// The state that is for it, once it is found.
    state: ?u32 = null,
};

/// Each control of `document` that could hold something, in tree order, touched or not: how many of a name there are is part of what is said of one.
fn controlsOf(arena: Allocator, document: *Instance) Allocator.Error![]Control {
    var controls: std.ArrayList(Control) = .empty;
    var forms: std.AutoHashMapUnmanaged(*Instance, Form) = .empty;
    var alike: Counts = .{ .arena = arena };
    var walk: Walk = .begin(document);
    while (walk.next()) |element| {
        const kind = Kind.of(element) orelse continue;
        const form: Form = if (form_associated.formOwner(element)) |owner| owner: {
            const known = try forms.getOrPut(arena, owner);
            if (!known.found_existing) {
                known.value_ptr.* = .of(owner);
                var hash: Hash = .of(Counts.What.forms);
                hash.add(known.value_ptr.told_by);
                hash.add(known.value_ptr.text);
                known.value_ptr.nth = try alike.next(hash.final());
            }
            break :owner known.value_ptr.*;
        } else .{};
        var place: Place = .{
            .kind = kind,
            .id = attribute(element, "id"),
            .name = attribute(element, "name"),
            .choice = switch (kind) {
                .checkbox, .radio => attribute(element, "value"),
                .custom => if (dom.element_data.of(element)) |data| data.localName() else "",
                else => "",
            },
            .form = form,
        };
        place.nth = try alike.next(place.sign(.same_place).?);
        _ = try alike.next(idSign(&place));
        _ = try alike.next(nameSign(&place));
        try controls.append(arena, .{ .element = element, .place = place });
    }
    // What only the whole document tells.
    for (controls.items) |*control| {
        if (alike.of.get(idSign(&control.place)).? > 1) control.place.id = "";
        control.place.is_alone = control.place.name.len > 0 and alike.of.get(nameSign(&control.place)).? == 1;
    }
    return controls.items;
}

fn idSign(place: *const Place) u64 {
    var hash: Hash = .of(Counts.What.ids);
    hash.add(place.id);
    return hash.final();
}

fn nameSign(place: *const Place) u64 {
    var hash: Hash = .of(Counts.What.names);
    hash.add(place.kind);
    hash.add(place.name);
    hash.add(place.choice);
    return hash.final();
}

/// How many were met of which the same is said.
const Counts = struct {
    arena: Allocator,
    of: std.AutoHashMapUnmanaged(u64, u32) = .empty,

    const What = enum(u8) { forms = 16, ids, names, options };

    /// One more of `sign`: how many came before it.
    fn next(self: *Counts, sign: u64) Allocator.Error!u32 {
        const known = try self.of.getOrPutValue(self.arena, sign, 0);
        defer known.value_ptr.* += 1;
        return known.value_ptr.*;
    }
};

/// The elements of a document that may be controls, in tree order. No script runs meanwhile.
const Walk = struct {
    root: *NodeBase,
    reader: dom.element_data.NodeReader,
    at: ?*NodeBase,

    fn begin(document: *Instance) Walk {
        const root = dom.instance_bridge.getNodeBase(@ptrCast(document)).?;
        const reader = dom.element_data.NodeReader.in(runtime.BrowserScope.ofInstance(document));
        return .{ .root = root, .reader = reader, .at = if (reader.exists()) root else null };
    }

    fn next(self: *Walk) ?*Instance {
        while (self.at) |last| {
            const node = dom.descendant_elements.elementAfter(last, self.root);
            self.at = node;
            if (dom.form_watch.nameMatters(self.reader.viewOf(node orelse return null).name)) return node.?.instance();
        }
        return null;
    }
};

/// The value of an attribute, borrowed; "" where there is none.
fn attribute(element: *Instance, comptime name: []const u8) []const u8 {
    const data = dom.element_data.of(element) orelse return "";
    return data.findValue(null, name) orelse "";
}

// ---------------------------------------------------------------------------
// What a control holds
// ---------------------------------------------------------------------------

const Held = union(enum(u8)) {
    text: []const u8,
    checked: bool,
    chosen: []const Option,
    /// A custom element's state that is a list of entries, those that are texts.
    entries: []const Entry,

    /// An option, by its value, and by how many options of that value come before it in its select.
    const Option = struct {
        value: []const u8,
        nth: u32,

        fn sign(self: Option) u64 {
            var hash: Hash = .of(Counts.What.options);
            hash.add(self.value);
            hash.add(self.nth);
            return hash.final();
        }
    };
    const Entry = struct { name: []const u8, value: []const u8 };
};

/// Whether `element` holds what is to be kept.
fn isKept(element: *Instance) bool {
    if (custom_elements.isFormAssociated(element)) {
        if (custom_elements.restorableState(element) == .none) return false;
    } else {
        const own = dom.form_controls.own(element);
        if (!own.is_set or own.is_secret or Kind.of(element) == null) return false;
    }
    return !autofill.isOff(element);
}

fn heldBy(arena: Allocator, element: *Instance, kind: Kind) !?Held {
    switch (kind) {
        .checkbox, .radio => return .{ .checked = try interfaces.HTMLInputElement.get_checked(element) },
        .textarea => return .{ .text = try taken(arena, element, try interfaces.HTMLTextAreaElement.get_value(element)) },
        .select, .select_many => {
            var chosen: std.ArrayList(Held.Option) = .empty;
            var alike: Counts = .{ .arena = arena };
            var options = optionsOf(element);
            while (options.next()) |option| {
                const value = try valueOf(arena, option.instance());
                const was: Held.Option = .{ .value = value, .nth = try alike.next((Held.Option{ .value = value, .nth = 0 }).sign()) };
                if (try interfaces.HTMLOptionElement.get_selected(option.instance())) try chosen.append(arena, was);
            }
            return .{ .chosen = chosen.items };
        },
        .custom => switch (custom_elements.restorableState(element)) {
            .none => return null,
            .text => |text| return .{ .text = text },
            .entries => |form_data| {
                var entries: std.ArrayList(Held.Entry) = .empty;
                for (interfaces.FormData.getEntriesForIterable(form_data) orelse return null) |entry| switch (entry.value) {
                    .usvstring => |text| try entries.append(arena, .{ .name = entry.name, .value = text }),
                    .file => {},
                };
                return .{ .entries = entries.items };
            },
        },
        else => return .{ .text = try taken(arena, element, try interfaces.HTMLInputElement.get_value(element)) },
    }
}

fn valueOf(arena: Allocator, option: *Instance) ![]const u8 {
    return taken(arena, option, try interfaces.HTMLOptionElement.get_value(option));
}

/// `text`, which a getter of `element` made, in `arena`.
fn taken(arena: Allocator, element: *Instance, text: runtime.DOMString) Allocator.Error![]const u8 {
    var made = text;
    defer made.deinit(element.ctx.allocator);
    return arena.dupe(u8, made.asSlice());
}

fn optionsOf(select: *Instance) dom.option_list.Options {
    return .of(dom.instance_bridge.getNodeBase(@ptrCast(select)).?);
}

// ---------------------------------------------------------------------------
// Giving it back
// ---------------------------------------------------------------------------

/// Gives each control of `document` what `bytes` have for it, in tree order.
fn giveBack(document: *Instance, bytes: []const u8) !void {
    const allocator = document.ctx.allocator;
    var arena_state: std.heap.ArenaAllocator = .init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const states = try read(arena, bytes);
    if (states.len == 0) return;
    const controls = try controlsOf(arena, document);
    try find(arena, states, controls);

    // A select shows its choice in its selectedcontent, which takes out what was there, and that can be a control whose turn is still to come. So each one
    // is held until its turn, and asked then whether it still is where it was.
    const Turn = struct { element: dom.node_holds.RefHold = .{}, kind: Kind, held: Held };
    var turns: std.ArrayList(Turn) = .empty;
    defer for (turns.items) |*turn| turn.element.set(null);
    for (controls) |control| {
        const state = states[control.state orelse continue];
        try turns.append(arena, .{ .kind = control.place.kind, .held = state.held });
        turns.items[turns.items.len - 1].element.set(control.element);
    }
    for (turns.items) |*turn| {
        const element = turn.element.get() orelse continue;
        if (!(interfaces.Node.get_isConnected(element) catch false)) continue;
        if ((interfaces.Node.get_ownerDocument(element) catch null) != document) continue;
        if (Kind.of(element) != turn.kind or !takesItBack(element, turn.kind)) continue;
        give(arena, element, turn.kind, turn.held) catch |err| log.warn("a control did not get back what it held: {}", .{err});
    }
}

/// Finds the control of each state (`Place.Round`).
fn find(arena: Allocator, states: []const State, controls: []Control) Allocator.Error!void {
    const is_found = try arena.alloc(bool, states.len);
    @memset(is_found, false);
    for (std.enums.values(Place.Round)) |round| {
        var by_sign: std.AutoHashMapUnmanaged(u64, *Control) = .empty;
        for (controls) |*control| if (control.state == null) {
            if (control.place.sign(round)) |sign| try by_sign.put(arena, sign, control);
        };
        for (states, is_found, 0..) |*state, *found, index| if (!found.*) {
            const control = by_sign.get(state.place.sign(round) orelse continue) orelse continue;
            // Each sign is one control's; the kept bytes could say it twice.
            if (control.state != null) continue;
            control.state = @intCast(index);
            found.* = true;
        };
    }
}

/// Whether `element` is one that may have its state back, now that its page has made it.
fn takesItBack(element: *Instance, kind: Kind) bool {
    if (form_associated.isDisabled(element)) return false;
    if (kind.canBeReadOnly() and form_associated.hasAttribute(element, "readonly")) return false;
    if (kind != .custom) {
        const own = dom.form_controls.own(element);
        if (own.by_user or own.is_secret) return false;
    }
    return !autofill.isOff(element);
}

fn give(arena: Allocator, element: *Instance, kind: Kind, held: Held) !void {
    switch (kind) {
        .checkbox, .radio => if (held == .checked) try interfaces.HTMLInputElement.set_checked(element, held.checked),
        .textarea => if (held == .text) try interfaces.HTMLTextAreaElement.set_value(element, .initInterned(held.text)),
        .select, .select_many => if (held == .chosen) try choose(arena, element, kind, held.chosen),
        .custom => try restoreCustom(element, held),
        else => if (held == .text) try interfaces.HTMLInputElement.set_value(element, .initInterned(held.text)),
    }
}

/// Chooses the options of `select` that were chosen. Where the page has none of them any more, the select stays as it is made.
fn choose(arena: Allocator, select: *Instance, kind: Kind, chosen: []const Held.Option) !void {
    var options: std.ArrayList(struct { element: dom.node_holds.RefHold, is_chosen: bool = false }) = .empty;
    defer for (options.items) |*option| option.element.set(null);
    var alike: Counts = .{ .arena = arena };
    var places: std.AutoHashMapUnmanaged(u64, u32) = .empty;
    var list = optionsOf(select);
    while (list.next()) |option| {
        const value = try valueOf(arena, option.instance());
        const nth = try alike.next((Held.Option{ .value = value, .nth = 0 }).sign());
        try places.put(arena, (Held.Option{ .value = value, .nth = nth }).sign(), @intCast(options.items.len));
        try options.append(arena, .{ .element = .{} });
        options.items[options.items.len - 1].element.set(option.instance());
    }
    var last: ?u32 = null;
    for (chosen) |was| {
        // The same one of those that share its value, or the last one where there are fewer.
        const some = alike.of.get((Held.Option{ .value = was.value, .nth = 0 }).sign()) orelse continue;
        const place = places.get((Held.Option{ .value = was.value, .nth = @min(was.nth, some - 1) }).sign()).?;
        options.items[place].is_chosen = true;
        last = place;
    }
    if (kind == .select) {
        if (last) |place| try interfaces.HTMLSelectElement.set_selectedIndex(select, @intCast(place));
        return;
    }
    if (last == null and chosen.len > 0) return;
    for (options.items) |*option| {
        const element = option.element.get() orelse continue;
        if (try interfaces.HTMLOptionElement.get_selected(element) != option.is_chosen) try interfaces.HTMLOptionElement.set_selected(element, option.is_chosen);
    }
}

/// HTML 4.13.7.3: "enqueue a custom element callback reaction with that element, callback name "formStateRestoreCallback", and « the state to be restored,
/// "restore" »".
fn restoreCustom(element: *Instance, held: Held) !void {
    switch (held) {
        .text => |text| custom_elements.enqueueCallback(element, .form_state_restore, .{ .form_state_restore = .{ .state = .fromStringRef(text), .mode = .restore } }),
        .entries => |entries| {
            const realm = element.ctx;
            const form_data = try interfaces.FormData.call_constructor(realm, .notPassed(), .notPassed());
            const generation = runtime.SlabAllocator.generationOf(form_data);
            // Without an engine nobody hears of it, and nobody else ends it.
            const kept = if (realm.hasEngine()) engine.retainValue(realm, .{ .instance = form_data }) catch |err| {
                form_data.releaseIfUnwrapped(generation);
                return err;
            } else return runtime.Instance.deinit(form_data);
            defer kept.release();
            for (entries) |entry| try interfaces.FormData.call_append(form_data, entry.name, entry.value);
            custom_elements.enqueueCallback(element, .form_state_restore, .{ .form_state_restore = .{ .state = .{ .instance = form_data }, .mode = .restore } });
        },
        .checked, .chosen => {},
    }
}

// ---------------------------------------------------------------------------
// The bytes
// ---------------------------------------------------------------------------

/// What an entry's persisted user state begins with. Another version of Crane may have kept something else: it is no state of ours then.
const version = "Crane form state 1\n";

const State = struct { place: Place, held: Held };

/// A place, or what is held: a number in four bytes, a text with its length in front, a list with its length in front, a struct field after field, and of a
/// union which one it is and that.
fn write(arena: Allocator, bytes: *std.ArrayList(u8), value: anytype) Allocator.Error!void {
    const Value = @TypeOf(value);
    switch (@typeInfo(Value)) {
        .int => {
            var four: [4]u8 = undefined;
            std.mem.writeInt(u32, &four, value, .little);
            try bytes.appendSlice(arena, &four);
        },
        .bool => try bytes.append(arena, @intFromBool(value)),
        .@"enum" => try bytes.append(arena, @backingInt(value)),
        .pointer => {
            try write(arena, bytes, std.math.cast(u32, value.len) orelse return error.OutOfMemory);
            if (Value == []const u8) try bytes.appendSlice(arena, value) else for (value) |one| try write(arena, bytes, one);
        },
        .@"struct" => inline for (comptime std.meta.fieldNames(Value)) |field| try write(arena, bytes, @field(value, field)),
        .@"union" => switch (value) {
            inline else => |held, which| {
                try write(arena, bytes, which);
                try write(arena, bytes, held);
            },
        },
        else => @compileError("no form of its own in the bytes: " ++ @typeName(Value)),
    }
}

const ReadError = error{ OutOfMemory, NotAState };

/// The states in `bytes`, which their texts borrow from; none of them where they are not what `write` makes, all of it.
fn read(arena: Allocator, bytes: []const u8) Allocator.Error![]const State {
    if (!std.mem.startsWith(u8, bytes, version)) return &.{};
    var rest = bytes[version.len..];
    var states: std.ArrayList(State) = .empty;
    while (rest.len > 0) try states.append(arena, readOne(State, arena, &rest) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.NotAState => return &.{},
    });
    return states.items;
}

fn readOne(comptime Value: type, arena: Allocator, rest: *[]const u8) ReadError!Value {
    switch (@typeInfo(Value)) {
        .int => return std.mem.readInt(u32, (try take(rest, 4))[0..4], .little),
        .bool => return switch ((try take(rest, 1))[0]) {
            0 => false,
            1 => true,
            else => error.NotAState,
        },
        .@"enum" => return std.enums.fromInt(Value, (try take(rest, 1))[0]) orelse error.NotAState,
        .pointer => |pointer| {
            const length = try readOne(u32, arena, rest);
            if (Value == []const u8) return take(rest, length);
            // Each has a byte at least: a length that the bytes cannot have asks for no memory.
            if (length > rest.len) return error.NotAState;
            const list = try arena.alloc(pointer.child, length);
            for (list) |*one| one.* = try readOne(pointer.child, arena, rest);
            return list;
        },
        .@"struct" => {
            var value: Value = undefined;
            inline for (comptime std.meta.fieldNames(Value)) |field| @field(value, field) = try readOne(@FieldType(Value, field), arena, rest);
            return value;
        },
        .@"union" => |of| switch (try readOne(of.tag_type.?, arena, rest)) {
            inline else => |which| return @unionInit(Value, @tagName(which), try readOne(@FieldType(Value, @tagName(which)), arena, rest)),
        },
        else => @compileError("no form of its own in the bytes: " ++ @typeName(Value)),
    }
}

fn take(rest: *[]const u8, length: usize) error{NotAState}![]const u8 {
    if (length > rest.len) return error.NotAState;
    defer rest.* = rest.*[length..];
    return rest.*[0..length];
}

const testing = std.testing;

/// Two states as a page's bytes have them, one of each sort of held value but one.
fn someBytes(arena: Allocator) ![]const u8 {
    var bytes: std.ArrayList(u8) = .empty;
    try bytes.appendSlice(arena, version);
    const states = [_]State{
        .{ .place = .{ .kind = .text, .id = "i", .name = "", .choice = "", .form = .{ .told_by = .action, .text = "/a", .nth = 2 }, .nth = 7 }, .held = .{ .text = "a\x00b" } },
        .{ .place = .{ .kind = .select_many, .id = "", .name = "s", .choice = "", .form = .{}, .is_alone = true }, .held = .{ .chosen = &.{ .{ .value = "x", .nth = 3 }, .{ .value = "", .nth = 4 } } } },
    };
    for (states) |state| {
        try write(arena, &bytes, state.place);
        try write(arena, &bytes, state.held);
    }
    return bytes.items;
}

test "what is written is read, and bytes that are not whole, or of another version, are no state at all" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const bytes = try someBytes(arena);
    const states = try read(arena, bytes);
    try testing.expectEqual(@as(usize, 2), states.len);
    try testing.expectEqualStrings("a\x00b", states[0].held.text);
    try testing.expectEqualStrings("/a", states[0].place.form.text);
    try testing.expectEqual(@as(u32, 7), states[0].place.nth);
    try testing.expect(states[1].place.is_alone and states[1].place.form.told_by == .no_form);
    try testing.expectEqual(@as(u32, 4), states[1].held.chosen[1].nth);

    // Cut anywhere, it has the states before the cut only where it ends with one of them; and no byte that is another one makes it read past the end.
    for (0..bytes.len) |length| {
        const cut = try read(arena, bytes[0..length]);
        try testing.expect(cut.len < 2);
    }
    const damaged = try arena.dupe(u8, bytes);
    for (0..damaged.len) |i| for ([_]u8{ 0x01, 0x80, 0xff }) |mask| {
        damaged[i] ^= mask;
        defer damaged[i] ^= mask;
        const said = try read(arena, damaged);
        if (i < version.len) try testing.expectEqual(@as(usize, 0), said.len);
    };
    try testing.expectEqual(@as(usize, 0), (try read(arena, "")).len);
}

test "reading a state survives every allocation failure" {
    var arena_state: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena_state.deinit();
    const bytes = try someBytes(arena_state.allocator());
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn run(allocator: Allocator, input: []const u8) !void {
            var arena: std.heap.ArenaAllocator = .init(allocator);
            defer arena.deinit();
            try testing.expectEqual(@as(usize, 2), (try read(arena.allocator(), input)).len);
        }
    }.run, .{bytes});
}
