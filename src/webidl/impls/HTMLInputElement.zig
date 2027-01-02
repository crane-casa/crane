//! Implementation for HTMLInputElement interface
//!
//! Spec: HTML § 4.10.5 The input element
//! https://html.spec.whatwg.org/multipage/input.html
//!
//! What is here is the element's state and what changes it:
//!
//!   * the type attribute's state and its value mode (§ 4.10.5.4 `value`),
//!     the type change steps and the value sanitization algorithms
//!   * checkedness, the radio button group, and the activation behaviour -
//!     a checkbox or radio button toggles (legacy-pre-activation) and fires
//!     input and change, a submit or image button submits its form owner, a
//!     reset button resets it
//!   * the text control selection APIs (§ 4.10.20), shared with textarea
//!     through form_associated.zig
//!   * stepUp() / stepDown() and valueAsNumber, over the types' string <->
//!     number conversions (§ 4.10.5.1.x) and the date and time microsyntaxes
//!     (§ 2.3.5)
//!
//! An Image Button's dimensions use the content attributes until its image
//! request and rendered box are available.

const std = @import("std");
const runtime = @import("runtime");
const forms = @import("html").forms;
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const HTMLInputElement = interfaces.HTMLInputElement;
const reflection = @import("dom").reflection;
const form_associated = @import("html").form_associated;
const dom = @import("dom");
const instance_bridge = dom.instance_bridge;
const NodeBase = dom.NodeBase;
const log = std.log.scoped(.forms);

/// `size` reflects, but not as its IDL says. html.idl (webref, and the live
/// spec) declares `[CEReactions, Reflect] attribute unsigned long size;`,
/// while 4.10.5.3.2's prose says "The size IDL attribute is limited to only
/// positive numbers and has a default value of 20" - which reflection-forms
/// and every engine follow. The generated reflection would implement the IDL
/// (default 0, no IndexSizeError), so this impl states the prose's modifiers.
const size_reflection: reflection.Spec = .{ .name = "size", .limit = .positive, .default = 20 };
const autofill = @import("html").autofill;

pub const State = HTMLInputElement.State;

pub const ImplError = error{
    NotImplemented,
};

// ============================================================================
// The type attribute's states (§ 4.10.5)
// ============================================================================

/// The type attribute's states, by keyword. "The missing value default and
/// the invalid value default are the Text state."
pub const InputType = enum {
    hidden,
    text,
    search,
    tel,
    url,
    email,
    password,
    date,
    month,
    week,
    time,
    @"datetime-local",
    number,
    range,
    color,
    checkbox,
    radio,
    file,
    submit,
    image,
    reset,
    button,

    pub fn keyword(self: InputType) []const u8 {
        return @tagName(self);
    }

    /// The state an attribute value maps to: its keyword ASCII
    /// case-insensitively, else Text.
    pub fn fromAttribute(value: ?[]const u8) InputType {
        const v = value orelse return .text;
        // By its length first: of the seven words that are the longest list of one length, most say no at their first letter.
        switch (v.len) {
            inline 3...8, 14 => |length| inline for (comptime std.meta.fieldNames(InputType), @typeInfo(InputType).@"enum".field_values) |field_name, field_value| {
                if (field_name.len == length and std.ascii.eqlIgnoreCase(v, field_name)) return @fromBackingInt(@intCast(field_value));
            },
            else => {},
        }
        return .text;
    }

    /// § 4.10.5.4 "The value IDL attribute ... in one of the following
    /// modes, which define its behavior".
    pub fn valueMode(self: InputType) ValueMode {
        return switch (self) {
            .hidden, .submit, .image, .reset, .button => .default,
            .checkbox, .radio => .default_on,
            .file => .filename,
            else => .value,
        };
    }

    /// Whether selectionStart, selectionEnd, selectionDirection,
    /// setRangeText() and setSelectionRange() apply: the Text, Search, URL,
    /// Telephone and Password states.
    pub fn selectionApplies(self: InputType) bool {
        return switch (self) {
            .text, .search, .url, .tel, .password => true,
            else => false,
        };
    }

    /// Whether select() applies: the text-entry states and the ones with a
    /// text field of their own.
    pub fn selectApplies(self: InputType) bool {
        return switch (self) {
            .text, .search, .url, .tel, .password, .email, .date, .month, .week, .time, .@"datetime-local", .number, .color, .file => true,
            else => false,
        };
    }

    /// Whether stepUp(), stepDown() and valueAsNumber apply.
    pub fn numeric(self: InputType) bool {
        return switch (self) {
            .date, .month, .week, .time, .@"datetime-local", .number, .range => true,
            else => false,
        };
    }
};

pub const ValueMode = enum { value, default, default_on, filename };

/// The element's type attribute's state.
pub fn typeOf(instance: *runtime.Instance) InputType {
    return InputType.fromAttribute(borrowedAttribute(instance, "type"));
}

/// `type`, a direct member (codegen/direct_members.zig).
pub fn direct_type(element: *const dom.NodeBase) []const u8 {
    return typeIn(element).keyword();
}

fn typeIn(element: *const dom.NodeBase) InputType {
    const data = dom.element_data.ofElement(element);
    return InputType.fromAttribute(data.valueAt(data.indexOfLocal("type") orelse return .text).?);
}

/// Borrow only across synchronous parsing, never across a mutation/callback.
fn borrowedAttribute(instance: *runtime.Instance, comptime name: []const u8) ?[]const u8 {
    const data = dom.element_data.of(instance) orelse return null;
    return (dom.element_data.getAttributeByNamespaceAndLocalName(data, null, name) orelse return null).value;
}

/// The value of a content attribute in no namespace, owned by the element's
/// allocator; null when absent.
fn attribute(instance: *runtime.Instance, comptime name: []const u8) ?[]u8 {
    return form_associated.attributeValue(instance.ctx.allocator, instance, name) catch null;
}

fn hasAttribute(instance: *runtime.Instance, comptime name: []const u8) bool {
    return form_associated.hasAttribute(instance, name);
}

fn setAttributeValue(instance: *runtime.Instance, comptime name: []const u8, value: []const u8) !void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned(name), .{ .domstring = runtime.DOMString.initInterned(value) });
}

// ============================================================================
// Internal state
// ============================================================================

const utils = @import("webidl").utils;
const Own = runtime.OwnState(State, InternalState);

/// https://html.spec.whatwg.org/multipage/input.html#concept-fe-value
///
/// `value` and `checked` are NOT reflections. Each is element state that starts
/// out tracking a content attribute and permanently detaches the moment anything
/// assigns to it - the "dirty value flag" and "dirty checkedness flag". So:
///
///     <input value="a">           .value -> "a"   (tracking the attribute)
///     el.setAttribute("value","b"); .value -> "b"   (still tracking)
///     el.value = "c";               .value -> "c"   (now dirty)
///     el.setAttribute("value","d"); .value -> "c"   (attribute no longer wins)
///
/// That last line is the one that matters for React: it sets .value directly,
/// and a later attribute write must not clobber what it set.
///
/// Dirtiness of the value is encoded as the optional being non-null: a clean
/// value is the value attribute, sanitized, computed when read - which is what
/// "set the value of the element to the value of the value content attribute
/// and run the value sanitization algorithm" leaves on every attribute change.
pub const InternalState = struct {
    /// In the input's own State (runtime.OwnState): a page checks a box that it has just made, or gives a field its value, and a
    /// block with a place in a table for it was a third of what the write cost.
    pub const embedded_in_state = true;
    /// The input's insertion and cloning steps, dispatched by kind
    /// (dom.node_steps; GitHub #653/#676).
    pub const node_steps: dom.node_steps.Steps = .{ .insertion = &insertionStepsCallback, .insertion_when = &insertionStepsAreFor, .cloning = &cloningSteps, .adopting = &imageAdoptingSteps, .attribute_changed = .ofQuiet(Stepped, attributeChangeSteps, changesQuietly) };
    /// An input that nobody wrote a value to, checked, edited or asked for an object is its attributes (`untouched`, `isChecked`;
    /// dom.plain_teardown, dom.prepared_elements). `getInternal` makes the state for who writes it.
    pub const plain_teardown: dom.plain_teardown.Level = .{ .ended_by = &endState };

    allocator: std.mem.Allocator,
    /// Owned. Non-null means the dirty value flag is set; always sanitized.
    value: ?[]u8 = null,
    /// What few inputs are written or asked for, made with the first of it (`restOf`). OWNED.
    rest: ?*Rest = null,
    /// The selection or text entry cursor (§ 4.10.20).
    selection: form_associated.TextSelection = .{},
    /// HTML 4.10.18.1: reset/commit state, independent of script value writes.
    user_validity: bool = false,
    /// It is an Image Button, or was one, and `ImageButtons` has what it keeps of its image.
    has_image: bool = false,
    /// Step 2 of the type change steps took the element's value from its
    /// value attribute (the control entered a value-mode state with the
    /// attribute present) and nothing has reset it since. The dirty value
    /// flag stays false and the value still follows the attribute; the bit
    /// only tells step 1 of a later type change that the value was stored on
    /// the element, as a dirty one is (typeChangeSteps has the evidence).
    /// WebKit keeps both facts in one field, m_valueIfDirty.
    value_taken_by_type_change: bool = false,
    /// Monotonic for this control; the style-created hook sets it once.
    has_style_state: bool = false,
    /// The element's checkedness, and its dirty checkedness flag. Set from
    /// the checked content attribute while not dirty. Read by `isChecked`, which
    /// asks the attribute itself where no state is made.
    checkedness: bool = false,
    dirty_checkedness: bool = false,
    /// The indeterminate IDL attribute's state.
    indeterminate: bool = false,
    /// Its type was password once: what it holds is one, though a page's "show" button has made it a text field since. No history keeps it.
    was_password: bool = false,
    /// What the legacy-pre-activation behaviour saved for the
    /// legacy-canceled-activation behaviour (`Rest.saved_checked_radio` too).
    saved_checkedness: bool = false,
    saved_indeterminate: bool = false,
    /// What the value comes to beside the input's own attributes, once somebody asked (`judgedOf`; GitHub #946). It stands until the value, a
    /// user's edit of it or one of those attributes is written: each writer below, and the attribute change steps, forget it.
    judged: Judged = .{},

    /// Its value beside its attributes: `forms.Problems.of_the_value`, and whether it is the empty string.
    const Judged = packed struct(u16) { problems: u7 = 0, known: bool = false, empty: bool = false, _: u7 = 0 };

    /// What few inputs have. A page writes most of those it makes a type, a value or a check, and its inputs are made as copies of one
    /// another, so each has the bytes above and only these have a block.
    const Rest = struct {
        validation: forms.Validation = .{},
        labels: form_associated.LabelsCache = .{},
        /// The last user edit's owned raw text. Null after every script value
        /// write/reset/type change; also records last-user-edit provenance.
        editor_text: ?[]u8 = null,
        bad_input: bool = false,
        /// Where the user is in a date and time control.
        parts_caret: dom.form_controls.PartsCaret = .{},
        selected_files: ?*runtime.Instance = null,
        selected_files_generation: u64 = 0,
        selected_files_realm: ?runtime.Context = null,
        files_traced: bool = false,
        files_made_here: bool = false,
        /// Selection API: this control's has-scheduled-selectionchange-event flag.
        selectionchange_scheduled: bool = false,
        /// Select event tasks still queued (form_associated.queueSelectEvent).
        pending_select_tasks: u32 = 0,
        saved_checked_radio: ?SavedRadio = null,
        /// An image button's selected coordinate (HTML 4.10.5.1.19).
        selected_coordinate: [2]i32 = .{ 0, 0 },

        const none: Rest = .{};
    };

    /// The rest of the state, to write: made now where the input has none.
    fn restOf(self: *InternalState) error{OutOfMemory}!*Rest {
        if (self.rest) |rest| return rest;
        const rest = try self.allocator.create(Rest);
        rest.* = .{};
        self.rest = rest;
        return rest;
    }

    /// The rest of the state, to read.
    inline fn restNow(self: *const InternalState) *const Rest {
        return self.rest orelse &Rest.none;
    }

    pub fn deinit(self: *InternalState) void {
        self.clearEditor();
        if (self.rest) |rest| {
            self.rest = null;
            rest.validation.deinit(self.allocator);
            // A labels NodeList a native read made, for an input its Browser's
            // final sweep reached with no deinit (GH #414); after the element's
            // own `labels.deinit`, nothing.
            rest.labels.orphaned();
            self.allocator.destroy(rest);
        }
        if (self.value) |v| self.allocator.free(v);
        self.value = null;
    }

    fn setValue(self: *InternalState, value: []const u8) !void {
        const copy = try self.allocator.dupe(u8, value);
        self.clearEditor();
        if (self.value) |old| self.allocator.free(old);
        self.value = copy;
    }

    fn clearValue(self: *InternalState) void {
        self.clearEditor();
        if (self.value) |old| self.allocator.free(old);
        self.value = null;
    }

    /// The first step of each of the two above, and of the end.
    fn clearEditor(self: *InternalState) void {
        self.judged = .{};
        const rest = self.rest orelse return;
        if (rest.editor_text) |raw| self.allocator.free(raw);
        rest.editor_text = null;
        rest.bad_input = false;
    }
};

/// What an Image Button keeps of its image (HTML 4.10.5.1.19), beside its state: few inputs are one, and what ends the loads of a
/// document or of a realm asks every one of its Browser's (`discardImageRealm`).
const ImageButton = struct {
    allocator: std.mem.Allocator,
    /// Persists across leaving/re-entering Image Button. OWNED.
    src: ?[]u8 = null,
    loader: ?*dom.style.engine.available_images.Loader = null,

    pub fn deinit(self: *ImageButton) void {
        if (self.loader) |loader| {
            self.loader = null;
            loader.destroy();
        }
        if (self.src) |src| self.allocator.free(src);
        self.src = null;
    }
};
const ImageButtons = runtime.InstanceRegistry(.html_input_element, ImageButton);

/// A radio button remembered across a dispatch, by generation.
const SavedRadio = struct {
    element: *runtime.Instance,
    generation: u64,

    fn isLive(self: SavedRadio) bool {
        return runtime.SlabAllocator.generationOf(self.element) == self.generation;
    }
};

/// What an input as it is made says of itself: no value of its own, no edit, no selection and no object made. (Whether it is
/// checked is its attribute's to say: `isChecked`.)
/// Its allocator is nobody's to use: a reader takes the element's realm's.
const untouched: InternalState = .{ .allocator = .failing };

/// The state of `instance`, or null while nothing made it, and for what is no input.
fn madeState(instance: *const runtime.Instance) ?*InternalState {
    return Own.get(instance);
}

/// What `instance`, an input, keeps of its image, or null: it never was an Image Button.
fn imageOf(instance: *const runtime.Instance) ?*ImageButton {
    return if (stateOf(instance).has_image) ImageButtons.get(instance) else null;
}

fn loaderOf(instance: *const runtime.Instance) ?*dom.style.engine.available_images.Loader {
    return (imageOf(instance) orelse return null).loader;
}

/// `madeState` for a reader.
fn stateOf(instance: *const runtime.Instance) *const InternalState {
    return madeState(instance) orelse &untouched;
}

/// The state of the input `instance` for a writer: made now where it has none. Null for what is no input, and without memory.
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Own.get(instance) orelse makeState(instance);
}

noinline fn makeState(instance: *runtime.Instance) ?*InternalState {
    const internal = Own.create(instance) catch return null;
    internal.* = .{ .allocator = instance.ctx.allocator, .checkedness = hasCheckedAttribute(instance) };
    return internal;
}

/// The checkedness of the input `instance`. While nothing else has said it, it is whether there is a checked content attribute: a
/// list's boxes that its markup checks have no state for that, and go as the others do (GitHub #2251).
fn isChecked(instance: *const runtime.Instance) bool {
    return if (madeState(instance)) |internal| internal.checkedness else hasCheckedAttribute(instance);
}

fn hasCheckedAttribute(instance: *const runtime.Instance) bool {
    return dom.element_data.ofElement(dom.node_base.ofState(instance.state)).indexOfStatic(comptime dom.attribute_names.comptimeLocalId("checked")) != null;
}

fn validationState(instance: *runtime.Instance) !*forms.Validation {
    return &(try (getInternal(instance) orelse return error.InvalidStateError).restOf()).validation;
}

fn constraintFlags(instance: *runtime.Instance) forms.ValidityFlags {
    return problemsOf(nodeOf(instance)).flags();
}

fn nodeOf(instance: *const runtime.Instance) *dom.NodeBase {
    return dom.node_base.ofState(instance.state);
}

/// What the input suffers from (HTML 4.10.21.1, and each state's own constraints).
fn problemsOf(element: *const dom.NodeBase) forms.Problems {
    const instance = element.instance();
    const given: forms.Given = .of(dom.element_data.ofElement(element));
    const internal = stateOf(instance);
    const rest = internal.restNow();
    var found: forms.Problems = .{ .custom_error = !rest.validation.custom_error.isEmpty() };
    const input_type: InputType = if (given.type) typeIn(element) else .text;
    // Text-entry requiredness depends on mutability; checkbox and file requiredness does not.
    switch (input_type) {
        .hidden, .submit, .image, .reset, .button, .color => return found,
        .radio => {
            found.value_missing = !isChecked(instance) and radioValueMissing(instance);
            return found;
        },
        .checkbox => {
            found.value_missing = given.required and !isChecked(instance);
            return found;
        },
        .file => {
            found.value_missing = given.required and (if (liveFiles(internal)) |files| (interfaces.FileList.get_length(files) catch 0) == 0 else true);
            return found;
        },
        // A text with no pattern beside it, that no user has typed, can only be missing.
        .text, .search, .tel, .password => if (!given.pattern and rest.editor_text == null) {
            if (given.required and isEmptyText(element, internal)) found.value_missing = isMutable(instance, input_type);
            return found;
        },
        .url, .email, .date, .month, .week, .time, .@"datetime-local", .number, .range => {},
    }
    const judged = judgedOf(instance, input_type) catch return found;
    found = @bitCast(@as(u16, @bitCast(found)) | judged.problems);
    // The value attribute may have given a control a value since whose dirty value flag is false.
    found.bad_input = judged.empty and rest.bad_input;
    if (judged.empty and given.required and input_type != .range) found.value_missing = isMutable(instance, input_type);
    return found;
}

/// Whether the value of an input in one of the four states of plain text is the empty string. Their sanitization takes newlines out of what the
/// attribute gives, and does nothing else.
fn isEmptyText(element: *const dom.NodeBase, internal: *const InternalState) bool {
    if (internal.value) |own| return own.len == 0;
    const data = dom.element_data.ofElement(element);
    const given = data.valueAt(data.indexOfLocal("value") orelse return true).?;
    return std.mem.indexOfNone(u8, given, "\r\n") == null;
}

/// What the value of `instance` comes to beside its attributes: what is kept of it, or worked out now and kept (`InternalState.judged`).
fn judgedOf(instance: *runtime.Instance, input_type: InputType) !InternalState.Judged {
    const kept = stateOf(instance).judged;
    if (kept.known) {
        if (@import("builtin").mode == .debug) @import("invariant").assert(kept == try judge(instance, input_type), @src());
        return kept;
    }
    const judged = try judge(instance, input_type);
    if (getInternal(instance)) |internal| internal.judged = judged;
    return judged;
}

fn judge(instance: *runtime.Instance, input_type: InputType) !InternalState.Judged {
    const value = try valueIn(instance, input_type);
    defer instance.ctx.allocator.free(value);
    const found = problemsOfValue(instance, input_type, value);
    return .{ .known = true, .empty = value.len == 0, .problems = @truncate(@as(u16, @bitCast(found))) };
}

/// The constraints of `value`, the input's own in the state `input_type`, beside the attributes that it stands with (HTML 4.10.5.3).
fn problemsOfValue(instance: *runtime.Instance, input_type: InputType, value: []const u8) forms.Problems {
    var found: forms.Problems = .{};
    switch (input_type) {
        .email => found.type_mismatch = forms.emailTypeMismatch(value, hasAttribute(instance, "multiple")),
        .url => found.type_mismatch = forms.urlTypeMismatch(instance.ctx.allocator, value) catch false,
        else => {},
    }
    switch (input_type) {
        .text, .search, .tel, .url, .email, .password => {
            // HTML 4.10.5.3.6: only these states support the pattern attribute.
            found.pattern_mismatch = patternMismatch(instance, input_type, value);
            // HTML 4.10.19.3–4: a dirty value last changed by a user edit,
            // measured in UTF-16 code units. Empty never suffers tooShort.
            if (stateOf(instance).restNow().editor_text != null) {
                const length = form_associated.utf16Length(value);
                const maximum = interfaces.HTMLInputElement.get_maxLength(instance) catch -1;
                const minimum = interfaces.HTMLInputElement.get_minLength(instance) catch -1;
                found.too_long = maximum >= 0 and length > @as(u32, @intCast(maximum));
                found.too_short = value.len != 0 and minimum >= 0 and length < @as(u32, @intCast(minimum));
            }
        },
        else => {},
    }
    if (input_type.numeric()) if (stringToNumber(input_type, value)) |number| {
        // HTML 4.10.5.3.7: only Time has a periodic domain. A reversed
        // range makes the open interval between max and min invalid.
        const minimum = minimumOf(instance, input_type);
        const maximum = maximumOf(instance, input_type);
        if (input_type == .time and minimum != null and maximum != null and minimum.? > maximum.?) {
            const in_gap = number < minimum.? and number > maximum.?;
            found.range_underflow = in_gap;
            found.range_overflow = in_gap;
        } else {
            found.range_underflow = if (minimum) |min| number < min else false;
            found.range_overflow = if (maximum) |max| number > max else false;
        }
        // HTML 4.10.5.3.8: an integral number of allowed steps from base.
        if (allowedValueStep(instance, input_type)) |step| {
            found.step_mismatch = if (input_type == .number or input_type == .range)
                numericStepMismatch(instance, value, step)
            else
                !isIntegral((number - stepBase(instance, input_type)) / step);
        }
    };
    return found;
}

/// HTML 4.10.5.3.6, the pattern attribute's two constraint validation
/// rules: the value is not the empty string, the element has a compiled
/// pattern regular expression, and that expression does not match the value
/// - or, where `multiple` applies and is set (Email, the one text-entry state
/// it applies to), does not match each of its values. `value` is the element's
/// value, already sanitized: for Email with `multiple`, its values joined by
/// commas, each stripped of ASCII whitespace.
fn patternMismatch(instance: *runtime.Instance, input_type: InputType, value: []const u8) bool {
    if (value.len == 0) return false;
    // Steps 1-2 of the compiled pattern regular expression: no attribute,
    // no expression.
    const pattern = attribute(instance, "pattern") orelse return false;
    defer instance.ctx.allocator.free(pattern);
    if (input_type == .email and hasAttribute(instance, "multiple")) {
        var values = std.mem.splitScalar(u8, value, ',');
        while (values.next()) |item| {
            const one = std.mem.trim(u8, item, "\t\n\x0c\r ");
            // Deviation from the spec text, which matches each value, an
            // empty one included ("a," against `a+` would mismatch): Blink
            // and WebKit both skip empty values - Blink's
            // BaseTextInputType::PatternMismatch splits with String::Split
            // (empty entries dropped) and PatternMismatchPerValue answers an
            // empty value with no mismatch; WebKit's
            // BaseTextInputType::patternMismatch iterates value.split(','),
            // which drops empty entries too.
            if (one.len == 0) continue;
            const matched = matchesPattern(instance, pattern, one) orelse return false;
            if (!matched) return true;
        }
        return false;
    }
    const matched = matchesPattern(instance, pattern, value) orelse return false;
    return !matched;
}

/// Whether `pattern`'s compiled pattern regular expression matches `value`
/// (HTML 4.10.5.3.6, steps 3-6 and "matches"), in the element's relevant
/// realm's agent; null when the element has no compiled pattern regular
/// expression - `pattern` is not a valid standalone UnicodeSets pattern -
/// which imposes no constraint. An engine that cannot match (NotSupported) is
/// read the same way, and so, since validity cannot fail, is running out of
/// memory.
fn matchesPattern(instance: *runtime.Instance, pattern: []const u8, value: []const u8) ?bool {
    return @import("engine").matchesPatternAttribute(instance.ctx, pattern, value) catch |err| {
        if (err == error.OutOfMemory) log.warn("pattern attribute not checked: out of memory", .{});
        return null;
    };
}

fn radioValueMissing(instance: *runtime.Instance) bool {
    // HTML 4.10.5.1.16: some group member is required, none is checked.
    // An empty name has no group (Blink RadioInputType::ValueMissing).
    var group = form_associated.radioGroup(instance) orelse return false;
    var required = false;
    while (group.next()) |member| {
        if (isChecked(member)) return false;
        required = required or hasAttribute(member, "required");
    }
    return required;
}

fn editorText(instance: *runtime.Instance) !runtime.DOMString {
    if (stateOf(instance).restNow().editor_text) |raw| return runtime.DOMString.initDupe(instance.ctx.allocator, raw);
    return get_value(instance);
}

fn liveFiles(internal: *const InternalState) ?*runtime.Instance {
    const rest = internal.restNow();
    const files = rest.selected_files orelse return null;
    // Check the saved realm, not a possibly retired Instance's ctx. Keeping
    // cross-realm Instances beyond their realm's teardown is a protocol gap;
    // the traced edge is the normal lifetime, this is only the teardown net.
    if (rest.files_traced and !(rest.selected_files_realm orelse return null).hasEngine()) return null;
    return forms.liveChild(files, rest.selected_files_generation);
}

fn dropFiles(instance: *runtime.Instance, internal: *InternalState) void {
    const rest = internal.rest orelse return;
    const native_child = if (rest.files_made_here and !rest.files_traced) liveFiles(internal) else null;
    if (rest.files_traced) @import("engine").forgetTracedChild(instance, .{ .name = "files" });
    rest.selected_files = null;
    rest.selected_files_realm = null;
    rest.files_traced = false;
    rest.files_made_here = false;
    if (native_child) |child| runtime.Instance.deinit(child);
}

fn emptySelectedFiles(instance: *runtime.Instance) void {
    // HTML filename value setter and reset: Chrome/Safari KEEP the FileList
    // and clear it in place (Blink FileInputType::SetValue; WebKit
    // FileInputType::setValue). Gecko HTMLInputElement::AfterSetFilesOrDirectories
    // drops its list instead; follow the browser majority, including when
    // inputs share a list.
    const files = liveFiles(stateOf(instance)) orelse return;
    // NotSupported: no FileList hook installed (an engine-free test build);
    // the list then stays as it is.
    dom.file_lists.clear(files) catch {};
}

fn userEdit(instance: *runtime.Instance, edit: dom.form_controls.UserEdit) !void {
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const input_type = typeOf(instance);
    const rest = try internal.restOf();
    const raw = try internal.allocator.dupe(u8, edit.text);
    errdefer internal.allocator.free(raw);
    // HTML Number state: the UI's text and the sanitized value are separate.
    // Blink NumberInputType::ConvertFromVisibleValue/HasBadInput retain the
    // inner editor and accept a trailing decimal separator while editing.
    const visible = edit.value orelse if (input_type == .number and raw.len > 1 and raw[raw.len - 1] == '.' and parseValidFloat(raw[0 .. raw.len - 1]) != null)
        raw[0 .. raw.len - 1]
    else
        raw;
    var sanitized = try sanitize(internal.allocator, instance, input_type, visible);
    defer sanitized.deinit(internal.allocator);
    const empty = sanitized.isEmpty();
    const is_same = edit.value != null and same: {
        const old = try valueIn(instance, input_type);
        defer internal.allocator.free(old);
        break :same std.mem.eql(u8, old, sanitized.asSlice());
    };
    // Parts that make no other value leave the dirty value flag as it is, as in Chrome.
    if (is_same) internal.clearEditor() else try internal.setValue(sanitized.asSlice());
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
    rest.editor_text = raw;
    internal.judged = .{};
    // The text of a number that is none, and the parts of a date that is none: "suffering from bad
    // input" (HTML 4.10.21.1, 4.10.5.1.7 to 4.10.5.1.12).
    rest.bad_input = (input_type == .number or edit.value != null) and raw.len != 0 and empty;
    if (edit.value != null) return;
    // HTML 4.10.19.3–4: only this non-IDL path records a user edit.
    const previous_selection = internal.selection;
    internal.selection = .{ .start = edit.selection_start, .end = edit.selection_end, .direction = .none };
    // Selection API selectionchange: user edits also notify an extent or
    // direction change, coalescing through this control's existing flag.
    if (!std.meta.eql(previous_selection, internal.selection))
        dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
}

fn partsCaret(instance: *runtime.Instance) ?*dom.form_controls.PartsCaret {
    const rest = (getInternal(instance) orelse return null).restOf() catch return null;
    return &rest.parts_caret;
}

/// ElementStyle notifies once, on creation, so value writes can use the
/// state they already loaded instead of looking up the Element again.
fn styleStateCreated(instance: *runtime.Instance) void {
    if (!isInput(instance)) return;
    const internal = getInternal(instance) orelse return;
    internal.has_style_state = true;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom.style.hooks.install(.{ .input_style_state_created = &styleStateCreated });
    // The steps other code runs on inputs.
    dom.attribute_change_steps.install("input", InternalState.node_steps.attribute_changed.?);
    dom.activation.install(.{
        .only_of = &interfaces.HTMLInputElement.vtable,
        .has = &hasActivationBehavior,
        .run = &runActivationBehavior,
        .legacy_pre_activation = &legacyPreActivation,
        .legacy_canceled_activation = &legacyCanceledActivation,
    });
    dom.form_controls.install(.{ .is = &isInput, .reset = &resetAlgorithm, .validity_flags = &constraintFlags, .user_validity = &userValidity, .set_user_validity = &setUserValidity, .user_edit = &userEdit, .own = &ownHeld, .parts_caret = &partsCaret, .stepped_value = &steppedValue, .editor_text = &editorText, .editor_selection = &editorSelection, .set_editor_selection = &setEditorSelection, .has_range_limitations = &hasRangeLimitations, .selected_coordinate = &selectedCoordinate });
    // An input removed from its tree while script held no wrapper of it is
    // an orphan nothing deinits: the states no deinit reached free their
    // value, editor text and custom validity at their Browser's end
    // (dom.orphan_states, lane orphanleak). Its validity object, made only
    // where an engine traces it, is the collector's.
    dom.orphan_states.installRegistrySweep(Own);
    dom.orphan_states.installRegistrySweep(ImageButtons);
    dom.image_sources.installImageButton(&pictureOf, &insteadOfPicture);
    dom.document_fetches.install(.{ .discard = discardImageRealm, .prepare_abort = prepareImageAbort, .abort = abortImageDocument });
}

/// HTML 4.10.5: "The cloning steps for input elements given node, copy, and
/// subtree are to propagate the value, dirty value flag, checkedness, dirty
/// checkedness flag, and indeterminateness from node to copy." Only an input
/// has them (dom.node_steps).
///
/// Beyond the spec's list, the value carries Crane's record that it was
/// last changed by a user edit - `editor_text`, the raw edit, and the
/// `bad_input` it left - which constraint validation reads (tooLong,
/// tooShort, badInput): Gecko HTMLInputElement::Clone copies
/// mLastValueChangeWasInteractive and Blink
/// TextControlElement::CloneNonAttributePropertiesFrom copies
/// last_change_was_user_edit_, so a clone of an edited control is as
/// invalid as the original (html/semantics/selectors/pseudo-classes/
/// invalid-after-clone.html, PASS in all three at wpt.fyi cc74d2669f).
fn cloningSteps(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) anyerror!bool {
    _ = subtree;
    // An untouched input's copy is one.
    const source = madeState(node) orelse return false;
    const target = getInternal(copy) orelse return error.OutOfMemory;
    // The value and its dirty value flag: a non-null value is a dirty one.
    if (source.value) |value| try target.setValue(value) else target.clearValue();
    // And whether a type change stored it (typeChangeSteps, step 1): WebKit
    // HTMLInputElement::copyNonAttributePropertiesFromElement copies
    // m_valueIfDirty, which holds that value.
    target.value_taken_by_type_change = source.value_taken_by_type_change;
    const edited = source.restNow();
    if (edited.editor_text != null or edited.bad_input) {
        const rest = try target.restOf();
        if (edited.editor_text) |raw| rest.editor_text = try target.allocator.dupe(u8, raw);
        rest.bad_input = edited.bad_input;
    }
    target.checkedness = source.checkedness;
    target.dirty_checkedness = source.dirty_checkedness;
    target.indeterminate = source.indeterminate;
    target.was_password = source.was_password;
    return true;
}

/// HTMLInputElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const internal = madeState(instance) orelse return;
    dropFiles(instance, internal);
    if (internal.rest) |rest| {
        rest.labels.deinit(instance);
        if (rest.validation.validity_traced) @import("engine").forgetTracedChild(instance, .{ .name = "validity" });
    }
    if (imageOf(instance)) |image| {
        image.deinit();
        ImageButtons.remove(instance);
    }
    internal.deinit();
    Own.remove(instance);
}

/// `deinitOwn`, where nobody but the heap hears of it: what is there is texts and truths, no object that script was given
/// (dom.plain_teardown.Level.ended_by). False, and nothing done, otherwise.
fn endState(instance: *runtime.Instance) bool {
    const internal = madeState(instance) orelse return true;
    if (internal.has_image) return false;
    if (internal.rest) |rest| if (rest.selected_files != null or rest.files_traced or rest.labels.list != null or rest.labels.traced or rest.validation.validity_traced) return false;
    deinitOwn(instance);
    return true;
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

fn isInput(instance: *runtime.Instance) bool {
    return form_associated.isInput(instance);
}

// ============================================================================
// Attribute change steps, insertion steps and the type change steps
// ============================================================================

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum {
    // Those that the judgement of the value reads (`InternalState.judged`), and nothing else of the steps: a direct writer makes such a change.
    value,
    pattern,
    min,
    max,
    step,
    minlength,
    maxlength,
    type,
    src,
    multiple,
    alpha,
    colorspace,
    checked,
    name,
    form,

    fn isOfTheValueAlone(self: Stepped) bool {
        return switch (self) {
            .value, .pattern, .min, .max, .step, .minlength, .maxlength => true,
            else => false,
        };
    }
};

/// dom.attribute_change_steps for input elements.
fn attributeChangeSteps(instance: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    if (!isInput(instance)) return;
    if (name.isOfTheValueAlone() or name == .type or name == .multiple) if (madeState(instance)) |made| {
        made.judged = .{};
    };
    if (name.isOfTheValueAlone()) return;
    const internal = stateOf(instance);
    if (name == .type) {
        const previous = InputType.fromAttribute(old_value);
        const now = InputType.fromAttribute(value);
        if (previous != now) typeChangeSteps(instance, previous, now);
    } else if (name == .src) {
        // The parser gives an element all of its attributes and tells of each then: with `type` before it, this one was read for that already. (While a button
        // has none, none is recorded.)
        const is_read = old_value == null and value != null and if (imageOf(instance)) |image| (if (image.src) |src| std.mem.eql(u8, src, value.?) else false) else false;
        if (typeOf(instance) == .image and !is_read) updateImageResource(instance, value, true);
    } else if (name == .multiple) {
        // HTML 4.10.5.1.5: setting or removing multiple runs the Email
        // state's value sanitization algorithm. A clean value is derived
        // from its attribute; an assigned value must be updated here.
        if (typeOf(instance) != .email) return;
        sanitizeOwn(instance, .email);
    } else if (name == .alpha or name == .colorspace) {
        // Color state: update a color well control color on either attribute
        // change. Clean values still reparse their value attribute on read.
        if (typeOf(instance) != .color) return;
        sanitizeOwn(instance, .color);
    } else if (name == .checked) {
        // "When the checked content attribute is added, if the control does
        // not have dirty checkedness, the user agent must set the checkedness
        // of the element to true; when the checked content attribute is
        // removed, if the control does not have dirty checkedness, the user
        // agent must set the checkedness of the element to false."
        if (internal.dirty_checkedness) return;
        if ((old_value == null) == (value == null)) return;
        // Without a state the attribute has said it by being there or not. One that was made since then began with that, so the
        // styles are told whatever it has.
        if (madeState(instance)) |made| made.checkedness = value != null;
        if (value != null and isRadio(instance)) uncheckOthersInGroup(instance);
        dom.style.dynamicStateChanged(instance);
    } else if (name == .name) {
        // The radio button group rule: the name changed.
        if (typeOf(instance) == .radio and isChecked(instance)) uncheckOthersInGroup(instance);
    } else if (name == .form) {
        // The radio button group rule: "the element's form owner changes" -
        // setting, changing or removing the form attribute resets the form
        // owner (4.10.18.3). The owner is computed when read
        // (form_associated.formOwner), so the rule runs on every such
        // change: with an unchanged owner the group is unchanged and its
        // other members are unchecked already. (radio-form-owner.html:
        // Chrome 157, Firefox 160, Safari 27.2 pass.)
        if (typeOf(instance) == .radio and isChecked(instance)) uncheckOthersInGroup(instance);
    }
}

/// Whether a change of `name` is the element's own affair (dom.attribute_change_steps TypeSteps.quiet): a type that changes the value, the
/// files or the edit of an input somebody wrote to sets another attribute and lets go of objects, and an image is looked for.
fn changesQuietly(instance: *runtime.Instance, name: Stepped) bool {
    return switch (name) {
        .src => false,
        .type => madeState(instance) == null and dom.element_data.ofElement(dom.node_base.ofState(instance.state)).indexOfStatic(comptime dom.attribute_names.comptimeLocalId("src")) == null,
        .multiple, .alpha, .colorspace => madeState(instance) == null,
        .checked, .name, .form => true,
        .value, .pattern, .min, .max, .step, .minlength, .maxlength => true,
    };
}

/// The value sanitization algorithm of the state `now`, on a value of the element's own (a clean one is sanitized when read).
fn sanitizeOwn(instance: *runtime.Instance, now: InputType) void {
    const internal = madeState(instance) orelse return;
    const dirty = internal.value orelse return;
    var sanitized = sanitize(internal.allocator, instance, now, dirty) catch return;
    defer sanitized.deinit(internal.allocator);
    internal.setValue(sanitized.asSlice()) catch {};
}

/// § 4.10.5 "When an input element's type attribute changes state".
fn typeChangeSteps(instance: *runtime.Instance, previous: InputType, now: InputType) void {
    // Crane's own note (`InternalState.was_password`), also of an empty one: it may be typed after it was made visible.
    if (previous == .password) if (getInternal(instance)) |made| {
        made.was_password = true;
    };
    const internal = madeState(instance) orelse {
        // An untouched input has no value, edit, files or selection for the steps to change. What is left: the image a button of that
        // state shows, step 2's note that the value was taken from the attribute, and step 5's rule for one that its attribute checks.
        if (now == .image) updateImageResource(instance, borrowedAttribute(instance, "src"), false);
        if (now == .radio and isChecked(instance)) uncheckOthersInGroup(instance);
        if (previous.valueMode() != .value and now.valueMode() == .value and hasAttribute(instance, "value"))
            (getInternal(instance) orelse return).value_taken_by_type_change = true;
        return;
    };
    internal.clearEditor();
    if (now == .image) updateImageResource(instance, borrowedAttribute(instance, "src"), false);
    // Blink/WebKit replace their FileInputType on a type change, so a later
    // return to File Upload starts a different empty selection/list.
    if (previous == .file or now == .file) dropFiles(instance, internal);
    const previous_mode = previous.valueMode();
    const new_mode = now.valueMode();
    if (previous_mode == .value and (new_mode == .default or new_mode == .default_on)) {
        // 1. "If the previous state ... put the value IDL attribute in the
        // value mode, and the element's value is not the empty string, and
        // the new state ... puts the value IDL attribute in either the
        // default mode or the default/on mode, then set the element's value
        // content attribute to the element's value."
        //
        // DEVIATION from the spec text (golden rule 2, no newer spec
        // involved; the integrator's ruling, 2026-11-11): the step runs only
        // for a value that was STORED on the element - a dirty value, or one
        // step 2 of an earlier type change took from the value attribute. A
        // value that only ever came from the value attribute is not written
        // back. The browsers split, mechanism by mechanism (sources read
        // 2026-11-11), and the two majorities together are Safari's shipping
        // behaviour:
        //   A. never stored (parsed, cloned, createElement + setAttribute,
        //      or after a form reset): Chrome and Safari do not write,
        //      Firefox writes - 2 to 1 against the text;
        //   B. stored by step 2 (hidden -> text -> hidden with a value
        //      attribute and no script or user write): Safari and Firefox
        //      write, Chrome does not - 2 to 1 for the text;
        //   a dirty value: all three write.
        // - Blink third_party/blink/renderer/core/html/forms/
        //   html_input_element.cc (9378deaa) UpdateType 570-577: `if
        //   (HasDirtyValue() && !non_attribute_value_.empty()) setAttribute(
        //   html_names::kValueAttr, AtomicString(non_attribute_value_));`;
        //   its step 2 (584-591) ends `has_dirty_value_ = false`, so B is
        //   not written.
        // - WebKit Source/WebCore/html/HTMLInputElement.cpp (1e916bfa)
        //   updateType 594-597: `if (didStoreValue && !willStoreValue) { if
        //   (auto dirtyValue = std::exchange(m_valueIfDirty, { });
        //   !dirtyValue.isEmpty()) setAttributeWithoutSynchronization(
        //   valueAttr, ...); }`; its step 2 (607-608) stores `m_valueIfDirty
        //   = sanitizeValue(attributeWithoutSynchronization(valueAttr))`,
        //   null only when there is no value attribute, so B is written.
        // - Gecko dom/html/HTMLInputElement.cpp (ca13b3aa) HandleTypeChange
        //   4808-4821: `if (oldValueMode == VALUE_MODE_VALUE &&
        //   !oldValue.IsEmpty()) SetAttr(kNameSpaceID_None, nsGkAtoms::value,
        //   oldValue, ...)`: the text.
        // WPT does not tell them apart - its type-change tests dirty the
        // value first: the-input-element/type-change-state.html 380/380 in
        // Chrome, Firefox and Safari, valueMode.html 40/40, clone.html 19/19
        // (wpt.fyi, run 76f5455a0a, 2026-11-11).
        //
        // Why Crane meets case A at all: the parser and a clone set an
        // element's whole attribute list before any change step runs (Blink's
        // and WebKit's order: Element.zig handleSetAttributes), so `type`'s
        // step runs with `value` in the list. Neither engine runs this step
        // then (Blink ParseAttribute 922-926 skips kByParser, and core/dom/
        // element.cc 1327-1328 clones the attributes before the value and
        // its flag; WebKit attributeChanged 820-823 returns unless the
        // change was made Directly), and a parsed `<input type=hidden
        // value="a&#10;b">` keeps its attribute in all three browsers.
        //
        // The value written stays the spec's, the element's value now (and
        // Firefox's). WebKit writes what step 2 saw even when the attribute
        // has changed since; only WebKit does.
        const stored = internal.value != null or internal.value_taken_by_type_change;
        internal.value_taken_by_type_change = false;
        if (stored) {
            const current = valueIn(instance, previous) catch return;
            defer internal.allocator.free(current);
            if (current.len > 0) {
                // The attribute change steps this runs see the new type; the
                // value is no longer the element's own.
                setAttributeValue(instance, "value", current) catch |err| {
                    log.warn("input value attribute not set on a type change: {}", .{err});
                };
            }
        }
    } else if (previous_mode != .value and new_mode == .value) {
        // 2. "set the value of the element to the value of the value content
        // attribute, if there is one, or the empty string otherwise, and then
        // set the control's dirty value flag to false."
        internal.clearValue();
        // The value the element now has was taken from the attribute by this
        // step: step 1 of a later type change writes it (case B above).
        // WebKit's m_valueIfDirty is non-null here exactly when the
        // attribute is present.
        internal.value_taken_by_type_change = hasAttribute(instance, "value");
    } else if (previous_mode != .filename and new_mode == .filename) {
        // 3. "set the value of the element to the empty string" - a File
        // Upload control's value is its selected files'.
        internal.clearValue();
        internal.value_taken_by_type_change = false;
    }
    // 4. (rendering). 5. Signal a type change: the radio button group rule.
    if (now == .radio and internal.checkedness) uncheckOthersInGroup(instance);
    // 6. The value sanitization algorithm of the new state, on a dirty value
    // (a clean one is sanitized when read).
    sanitizeOwn(instance, now);
    // 7-9. Newly selectable: the text entry cursor at the beginning, the
    // direction "none".
    if (!previous.selectionApplies() and now.selectionApplies()) {
        internal.selection = .{};
    }
}

/// Radio group normalization after connection or joining a form owner.
/// Form ownership also changes when inserted into a detached form; merely
/// joining a detached tree without an owner does not trigger this rule.
/// Two states have something to do where they come to, and most inputs are in neither of them.
fn insertionStepsAreFor(node: *const NodeBase) bool {
    const data = dom.element_data.ofElement(node);
    const value = data.valueAt(data.indexOfLocal("type") orelse return false).?;
    // Both words are of one length: the type of a list's every checkbox was compared with those of its own, letter by letter.
    comptime std.debug.assert("image".len == "radio".len);
    if (value.len != "image".len) return false;
    return switch (InputType.fromAttribute(value)) {
        .image, .radio => true,
        else => false,
    };
}

fn insertionStepsCallback(node: *NodeBase) bool {
    if (node.node_type != 1) return false;
    const instance_ptr = instance_bridge.getInstance(node) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    if (!isInput(instance)) return false;
    if (!insertionStepsAreFor(node)) return false;
    var acted = false;
    if (typeOf(instance) == .image and loaderOf(instance) == null) {
        updateImageResource(instance, borrowedAttribute(instance, "src"), false);
        acted = true;
    }
    if (typeOf(instance) != .radio or !isChecked(instance)) return acted;
    if (!(interfaces.Node.get_isConnected(instance) catch false) and form_associated.formOwner(instance) == null) return acted;
    uncheckOthersInGroup(instance);
    return true;
}

/// HTML image button triggers: src set/changed always; re-entry only when
/// src differs from the value when it was last an Image Button. Removal
/// records absence but is not itself a fetch trigger.
fn updateImageResource(instance: *runtime.Instance, source: ?[]const u8, force: bool) void {
    // Nothing is recorded of one that has no source and never had.
    if (source == null and imageOf(instance) == null) return;
    const image = imageOf(instance) orelse madeImage(instance) orelse return;
    if (!force) if (source) |src| if (image.src) |previous| {
        if (std.mem.eql(u8, previous, src)) return;
    };
    const copy = if (source) |src| image.allocator.dupe(u8, src) catch return else null;
    if (image.src) |previous| image.allocator.free(previous);
    image.src = copy;
    const src = copy orelse "";
    if (src.len == 0) {
        // It names no picture, and the button has none (dom.style.engine.available_images.Loader.start says why).
        if (image.loader) |loader| if (loader.forget()) pictureChanged(instance);
        return;
    }
    if (image.loader == null)
        image.loader = dom.style.engine.available_images.Loader.create(instance) catch return;
    image.loader.?.start(src, .{ .initiator = .input, .changed = &pictureChanged }) catch {};
}

/// The picture is another one: the layout is told, as of an img's (HTMLImageElement `naturalSizeChanged`).
fn pictureChanged(instance: *runtime.Instance) void {
    @import("html").layout_reads.invalidate(instance);
}

/// How large the picture of an image button is (dom.image_sources), once there is one.
fn pictureOf(instance: *runtime.Instance) ?*const dom.style.engine.available_images.Image {
    if (typeOf(instance) != .image) return null;
    return (loaderOf(instance) orelse return null).image;
}

/// What stands in its place where there is none: "a button whose content is the element's alternative text" (HTML 15.4.2), but while the
/// picture is on its way (GitHub #1505).
fn insteadOfPicture(instance: *runtime.Instance) dom.image_sources.Instead {
    if (typeOf(instance) != .image) return .nothing;
    return if (loaderOf(instance)) |loader| (if (loader.expectsImage()) .nothing else .text) else .text;
}

/// The record of `instance`'s image, made now; null without memory.
fn madeImage(instance: *runtime.Instance) ?*ImageButton {
    const internal = getInternal(instance) orelse return null;
    // createIn: the registry owns the block and returns it to the arena on remove, and frees and reports a dead input's that is at
    // this address.
    const image = ImageButtons.createIn(instance, runtime.arenaOf(instance)) catch return null;
    image.* = .{ .allocator = instance.ctx.allocator };
    internal.has_image = true;
    return image;
}

fn imageAdoptingSteps(instance: *runtime.Instance, _: ?*runtime.Instance) void {
    if (loaderOf(instance)) |loader| loader.cancel();
    if (typeOf(instance) == .image) updateImageResource(instance, borrowedAttribute(instance, "src"), true);
}

fn discardImageRealm(realm: runtime.Context) void {
    var iterator = ImageButtons.iterator(realm.browserScope() orelse return) orelse return;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| {
        if (loader.realm == realm) loader.cancel();
    };
}

fn prepareImageAbort(document: *runtime.Instance) bool {
    var iterator = ImageButtons.iterator(runtime.BrowserScope.ofInstance(document)) orelse return false;
    var marked = false;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| {
        marked = loader.markAbort(document) or marked;
    };
    return marked;
}

fn abortImageDocument(document: *runtime.Instance) void {
    var iterator = ImageButtons.iterator(runtime.BrowserScope.ofInstance(document)) orelse return;
    while (iterator.next()) |entry| if (entry.internal.loader) |loader| loader.abortMarked(document);
}

// ============================================================================
// Checkedness and the radio button group
// ============================================================================

/// Set the element's checkedness; a radio button that becomes checked
/// unchecks the others in its group.
fn setCheckedness(instance: *runtime.Instance, checked: bool) void {
    if (madeState(instance) == null and isChecked(instance) == checked) {
        // As its attribute says: it needs no state for that.
        if (checked and isRadio(instance)) uncheckOthersInGroup(instance);
        return;
    }
    setCheckednessOf(instance, getInternal(instance) orelse return, checked);
}

/// `setCheckedness` for a caller that has the element's state.
inline fn setCheckednessOf(instance: *runtime.Instance, internal: *InternalState, checked: bool) void {
    const changed = internal.checkedness != checked;
    internal.checkedness = checked;
    if (checked and isRadio(instance)) uncheckOthersInGroup(instance);
    if (changed) dom.style.dynamicStateChanged(instance);
}

/// Whether the element's type attribute's state is Radio Button (`typeOf`), read by the attribute's number.
fn isRadio(instance: *const runtime.Instance) bool {
    const attributes = dom.element_data.ofElement(dom.node_base.ofState(instance.state));
    const index = attributes.indexOfStatic(comptime dom.attribute_names.comptimeLocalId("type")) orelse return false;
    const value = attributes.valueAt(index) orelse return false;
    return value.len == "radio".len and std.ascii.eqlIgnoreCase(value, "radio");
}

/// Whether `other` is another button of `instance`'s radio button group.
fn inSameGroup(instance: *runtime.Instance, other: *runtime.Instance) bool {
    if (other == instance) return false;
    var group = form_associated.radioGroup(instance) orelse return false;
    while (group.next()) |button| if (button == other) return true;
    return false;
}

/// "The checkedness state of all the other elements in the same radio
/// button group must be set to false." The styles are told of each that was
/// on, once the group has been gone through: that may be a list of the
/// document's own, which they may have made anew while they look for whom
/// the change reaches (style/form_invalidation.zig).
fn uncheckOthersInGroup(instance: *runtime.Instance) void {
    // One is on at most, or two where a form that kept them apart has gone: there is another round only for more than there is room for.
    var turned_off: [4]*runtime.Instance = undefined;
    while (true) {
        var len: usize = 0;
        var group = form_associated.radioGroup(instance) orelse return;
        while (group.next()) |button| if (button != instance and isChecked(button)) {
            // (Without memory for its state it stays what its attribute says.)
            (getInternal(button) orelse continue).checkedness = false;
            turned_off[len] = button;
            len += 1;
            if (len == turned_off.len) break;
        };
        for (turned_off[0..len]) |button| dom.style.dynamicStateChanged(button);
        if (len < turned_off.len) return;
    }
}

/// The checked radio button in `instance`'s group other than itself, if any.
fn checkedInGroup(instance: *runtime.Instance) ?*runtime.Instance {
    var group = form_associated.radioGroup(instance) orelse return null;
    while (group.next()) |button| if (button != instance and isChecked(button)) return button;
    return null;
}

// ============================================================================
// Activation behaviour (§ 4.10.5 and each state's input activation behavior)
// ============================================================================

fn hasActivationBehavior(target: *runtime.Instance) bool {
    return form_associated.isInput(target);
}

/// "The legacy-pre-activation behavior for input elements": a checkbox
/// toggles (and stops being indeterminate); a radio button remembers its
/// group's checked button and becomes checked.
fn legacyPreActivation(instance: *runtime.Instance) void {
    const internal = getInternal(instance) orelse return;
    switch (typeOf(instance)) {
        .checkbox => {
            internal.saved_checkedness = internal.checkedness;
            internal.saved_indeterminate = internal.indeterminate;
            // A user's (or click()'s) change of checkedness is an
            // interaction that changes it: the dirty checkedness flag.
            internal.dirty_checkedness = true;
            setCheckedness(instance, !internal.checkedness);
            internal.indeterminate = false;
        },
        .radio => {
            const saved: ?SavedRadio = if (checkedInGroup(instance)) |checked|
                .{ .element = checked, .generation = runtime.SlabAllocator.generationOf(checked) }
            else
                null;
            if (saved != null or internal.rest != null) (internal.restOf() catch return).saved_checked_radio = saved;
            internal.saved_checkedness = internal.checkedness;
            internal.dirty_checkedness = true;
            setCheckedness(instance, true);
        },
        else => {},
    }
}

/// "The legacy-canceled-activation behavior for input elements": undo it.
fn legacyCanceledActivation(instance: *runtime.Instance) void {
    const internal = madeState(instance) orelse return;
    switch (typeOf(instance)) {
        .checkbox => {
            internal.checkedness = internal.saved_checkedness;
            internal.indeterminate = internal.saved_indeterminate;
            dom.style.dynamicStateChanged(instance);
        },
        .radio => {
            // The remembered button, if it is still in this element's group,
            // is checked again; otherwise this element is unchecked.
            const saved = internal.restNow().saved_checked_radio;
            if (internal.rest) |rest| rest.saved_checked_radio = null;
            if (saved) |radio| if (radio.isLive() and inSameGroup(instance, radio.element)) {
                setCheckedness(radio.element, true);
                return;
            };
            internal.checkedness = false;
            dom.style.dynamicStateChanged(instance);
        },
        else => {},
    }
}

/// "The activation behavior for input elements element, given event". A checkbox and a radio button end the click, and a button that submits or resets its form; no other does.
fn runActivationBehavior(instance: *runtime.Instance, event: *runtime.Instance, dispatched_at: *runtime.Instance) bool {
    const input_type = typeOf(instance);
    // 1. Not mutable (disabled; readonly where it applies), and neither a
    // checkbox nor a radio button: nothing.
    if (!isMutable(instance, input_type) and input_type != .checkbox and input_type != .radio) return false;
    const ends = switch (input_type) {
        .checkbox, .radio => true,
        .submit, .image, .reset => form_associated.formOwner(instance) != null,
        else => false,
    };
    // 2. The input activation behavior of the state.
    switch (input_type) {
        .checkbox, .radio => {
            if (input_type == .radio) {
                // All three browsers gate radio input/change on changed
                // checkedness (wpt.fyi 0f26972422, radio-click-events).
                // Blink RadioInputType::RunInputActivationBehavior compares
                // the pre-activation state with the post-click state. The
                // spec's unconditional steps below omit that condition.
                const internal = stateOf(instance);
                if (internal.saved_checkedness == internal.checkedness) return true;
            }
            // 1. If the element is not connected, then return.
            if (!(interfaces.Node.get_isConnected(instance) catch false)) return true;
            // Firefox 158 + Safari 27 (integrator Q24 probe, 2026-10-27)
            // mark user validity for successful scripted activation too;
            // Chrome 156 differs. WebKit didDispatchClick reaches
            // dispatchFormControlChangeEvent without a trusted-event gate.
            // Cancellation has already run legacyCanceledActivation instead.
            setUserValidity(instance, true) catch return true;
            // 2. Fire input, bubbling and composed. 3. Fire change, bubbling.
            _ = dom.fire_event.fire(instance, "input", .{ .bubbles = true, .composed = true }) catch |err| {
                log.warn("input event not fired: {}", .{err});
            };
            _ = dom.fire_event.fire(instance, "change", .{ .bubbles = true }) catch |err| {
                log.warn("change event not fired: {}", .{err});
            };
        },
        .submit, .image => {
            // 1. No form owner: nothing. 2. (Fully active.) 3. Submit the
            // form owner from the element, with userInvolvement set to
            // event's user navigation involvement. (Image: "if the user
            // activated the control while explicitly selecting a coordinate,
            // then set the element's selected coordinate to that coordinate.")
            if (input_type == .image) if (getInternal(instance)) |internal| {
                (internal.restOf() catch return true).selected_coordinate = coordinateOf(event);
            };
            if (form_associated.formOwner(instance)) |owner| dom.form_submission.submit(owner, instance, userInvolvement(event)) catch |err| {
                log.warn("form not submitted: {}", .{err});
            };
        },
        .reset => {
            // 1. No form owner: nothing. 2. (Fully active.) 3. Reset the form
            // owner.
            if (form_associated.formOwner(instance)) |owner| dom.form_submission.reset(owner) catch |err| {
                log.warn("form not reset: {}", .{err});
            };
        },
        .file, .color => showPickerIfApplicable(instance, input_type),
        else => {},
    }
    // 3. If element has a form owner and element's type attribute is not in the Button state, then return.
    if (input_type != .button and form_associated.formOwner(instance) != null) return ends;
    // 4. Run the popover target attribute activation behavior.
    @import("html").popover.targetAttributeActivation(instance, dispatched_at);
    return ends;
}

/// Where in the button the click that activates it is: its offset, as in Chrome
/// (ImageInputType::ExtractClickLocation) - (0, 0) for a click that nothing
/// points with (a key, `click()`: a pointer of no type that is at 0, 0) and for
/// an event that is no mouse event.
fn coordinateOf(event: *runtime.Instance) [2]i32 {
    if (event.stateAs(interfaces.MouseEvent.State) == null) return .{ 0, 0 };
    if (event.stateAs(interfaces.PointerEvent.State) != null) {
        var pointer_type = interfaces.PointerEvent.get_pointerType(event) catch return .{ 0, 0 };
        defer pointer_type.deinit(event.ctx.allocator);
        const nowhere = (interfaces.MouseEvent.get_clientX(event) catch 0) == 0 and (interfaces.MouseEvent.get_clientY(event) catch 0) == 0;
        if (pointer_type.asSlice().len == 0 and nowhere) return .{ 0, 0 };
    }
    return .{
        std.math.lossyCast(i32, interfaces.MouseEvent.get_offsetX(event) catch 0),
        std.math.lossyCast(i32, interfaces.MouseEvent.get_offsetY(event) catch 0),
    };
}

fn selectedCoordinate(instance: *runtime.Instance) [2]i32 {
    return stateOf(instance).restNow().selected_coordinate;
}

/// An event's "user navigation involvement": "activation" when it is
/// trusted, "none" otherwise.
fn userInvolvement(event: *runtime.Instance) dom.form_submission.UserInvolvement {
    const trusted = interfaces.Event.get_isTrusted(event) catch false;
    return if (trusted) .activation else .none;
}

/// "Mutable": not disabled, and not readonly where readonly applies.
fn isMutable(instance: *runtime.Instance, input_type: InputType) bool {
    if (form_associated.isDisabled(instance)) return false;
    const readonly_applies = switch (input_type) {
        .text, .search, .url, .tel, .email, .password, .date, .month, .week, .time, .@"datetime-local", .number => true,
        else => false,
    };
    return !(readonly_applies and hasAttribute(instance, "readonly"));
}

fn userValidity(instance: *runtime.Instance) bool {
    return stateOf(instance).user_validity;
}

fn setUserValidity(instance: *runtime.Instance, value: bool) !void {
    if (stateOf(instance).user_validity != value) {
        const internal = getInternal(instance) orelse return error.InvalidStateError;
        internal.user_validity = value;
        dom.style.dynamicStateChanged(instance);
    }
}

/// dom.form_controls: the dirty value flag, or for what is checked the dirty checkedness flag; and who set it.
fn ownHeld(instance: *runtime.Instance) dom.form_controls.Own {
    const internal = madeState(instance) orelse return .{};
    return .{
        .is_set = switch (typeOf(instance)) {
            .checkbox, .radio => internal.dirty_checkedness,
            else => internal.value != null,
        },
        .by_user = internal.user_validity or internal.restNow().editor_text != null,
        .is_secret = internal.was_password or typeOf(instance) == .password,
    };
}

/// dom.form_controls: "The reset algorithm for input elements is to set the
/// user validity, dirty value flag, and dirty checkedness flag back to
/// false, set the value of the element to the value of the value content
/// attribute, if there is one, or the empty string otherwise, set the
/// checkedness of the element to true if the element has a checked content
/// attribute and false if it does not, empty the list of selected files,
/// and then invoke the value sanitization algorithm, if the type
/// attribute's current state defines one."
fn resetAlgorithm(instance: *runtime.Instance) void {
    if (madeState(instance)) |internal| {
        internal.user_validity = false;
        internal.clearValue();
        // The value is the attribute's again: nothing is stored on the element
        // (typeChangeSteps, step 1; WebKit HTMLInputElement::reset's
        // `setValue({ })` leaves m_valueIfDirty null).
        internal.value_taken_by_type_change = false;
        emptySelectedFiles(instance);
        internal.dirty_checkedness = false;
    }
    setCheckedness(instance, hasAttribute(instance, "checked"));
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, stateOf(instance).has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
}

// ============================================================================
// The value (§ 4.10.5.4 `value`)
// ============================================================================

/// The element's value as the given state reads it, owned by the
/// element's allocator.
fn valueIn(instance: *runtime.Instance, input_type: InputType) ![]u8 {
    const internal = stateOf(instance);
    const allocator = instance.ctx.allocator;
    return switch (input_type.valueMode()) {
        // "value": the element's value - the dirty one, or the value
        // attribute sanitized.
        .value => if (internal.value) |v| allocator.dupe(u8, v) else blk: {
            const given = borrowedAttribute(instance, "value") orelse "";
            var sanitized = try sanitize(allocator, instance, input_type, given);
            // The getter promises owned storage; a clean sanitizer result
            // borrows its input only until this synchronous copy.
            defer sanitized.deinit(allocator);
            break :blk allocator.dupe(u8, sanitized.asSlice());
        },
        // "default": the value attribute, or the empty string.
        .default => attribute(instance, "value") orelse allocator.dupe(u8, ""),
        // "default/on": the value attribute, or "on".
        .default_on => attribute(instance, "value") orelse allocator.dupe(u8, "on"),
        .filename => blk: {
            const files = liveFiles(internal) orelse break :blk allocator.dupe(u8, "");
            const first = (try interfaces.FileList.call_item(files, 0)) orelse break :blk allocator.dupe(u8, "");
            var name = try interfaces.File.get_name(first);
            defer name.deinit(first.ctx.allocator);
            break :blk std.fmt.allocPrint(allocator, "C:\\fakepath\\{s}", .{name.asSlice()});
        },
    };
}

/// The element's value in its current state; owned by the element's
/// allocator.
fn currentValue(instance: *runtime.Instance) ![]u8 {
    return valueIn(instance, typeOf(instance));
}

/// The relevant value's length, in UTF-16 code units, for the selection:
/// the text the control shows. After a user edit that is the editor text,
/// which for email and number can differ from the sanitized value (HTML: the
/// user agent "may transform the value for display and editing"; the
/// selection is of "the contents of the text control" - Blink's and WebKit's
/// inner editor: the-input-element/email-set-value.html, all three browsers).
fn relevantValueLength(instance: *runtime.Instance) u32 {
    if (stateOf(instance).restNow().editor_text) |raw| return form_associated.utf16Length(raw);
    const text = currentValue(instance) catch return 0;
    defer instance.ctx.allocator.free(text);
    return form_associated.utf16Length(text);
}

/// Getter for value
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    const text = try currentValue(instance);
    if (text.len == 0) {
        instance.ctx.allocator.free(text);
        return runtime.DOMString.initEmpty();
    }
    return runtime.DOMString.initOwned(text);
}

/// `value`, a direct member, where the value is a text that is kept: the control's own once it has one, else the attribute's. What
/// the sanitization changes of the attribute, a value put together and a very long one are the getter's.
pub fn direct_value(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
    const input_type = typeIn(element);
    return keptText(element, input_type, if (input_type.valueMode() == .value) stateOf(element.instance()).value else null);
}

/// `direct_value` of a control of the type `input_type`, whose text is `own` once it has one of its own.
fn keptText(element: *const dom.NodeBase, input_type: InputType, own: ?[]const u8) error{AskGeneric}![]const u8 {
    const mode = input_type.valueMode();
    if (mode == .filename) return error.AskGeneric;
    const text = own orelse attribute: {
        const data = dom.element_data.ofElement(element);
        const index = data.indexOfLocal("value");
        // Of the sanitizations, these four's alone take newlines out and do nothing else.
        if (mode == .value) switch (input_type) {
            .text, .search, .tel, .password => if (index != null and std.mem.indexOfAny(u8, data.valueAt(index.?).?, "\r\n") != null) return error.AskGeneric,
            else => return error.AskGeneric,
        };
        break :attribute data.valueAt(index orelse return if (mode == .default_on) "on" else "").?;
    };
    return if (text.len > 1 << 16) error.AskGeneric else text;
}

/// Setter for value, by mode.
pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    const input_type = typeOf(instance);
    switch (input_type.valueMode()) {
        .value => {
            // 1. Let oldValue be the element's value.
            const old = try valueIn(instance, input_type);
            defer internal.allocator.free(old);
            // 2-4. Set the value to the new value, set the dirty value flag,
            // and invoke the value sanitization algorithm.
            var sanitized = try sanitize(internal.allocator, instance, input_type, value.asSlice());
            defer sanitized.deinit(internal.allocator);
            const changed = !std.mem.eql(u8, old, sanitized.asSlice());
            const end = if (changed) form_associated.utf16Length(sanitized.asSlice()) else 0;
            try internal.setValue(sanitized.asSlice());
            // 5. "If the element's value (after applying the value
            // sanitization algorithm) is different from oldValue, and the
            // element has a text entry cursor position, move the text entry
            // cursor position to the end of the text control, unselecting any
            // selected text and resetting the selection direction to "none"."
            if (changed) {
                internal.selection = .{ .start = end, .end = end, .direction = .none };
                dom.style.dynamicStateChanged(instance);
                dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
                if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
            }
        },
        // "default" and "default/on": set the value content attribute.
        .default, .default_on => try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("value"), .{ .domstring = value }),
        // "filename": the empty string empties the list of selected files;
        // anything else throws.
        .filename => {
            if (value.asSlice().len != 0) return runtime.exception_text.fail(error.InvalidStateError, "The value of a file input can be set to the empty string only.");
            emptySelectedFiles(instance);
            dom.style.dynamicStateChanged(instance);
        },
    }
}

// ============================================================================
// Value sanitization (§ 4.10.5.1.x "value sanitization algorithm")
// ============================================================================

fn isNewline(c: u8) bool {
    return c == '\n' or c == '\r';
}

/// Infra's ASCII whitespace: TAB, LF, FF, CR and SPACE.
fn isAsciiWhitespace(c: u8) bool {
    return c == '\t' or c == '\n' or c == 0x0C or c == '\r' or c == ' ';
}

fn stripNewlines(allocator: std.mem.Allocator, text: []const u8) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    for (text) |c| {
        if (!isNewline(c)) try out.append(allocator, c);
    }
    return out.toOwnedSlice(allocator);
}

fn trimAsciiWhitespace(text: []const u8) []const u8 {
    return std.mem.trim(u8, text, "\t\n\x0C\r ");
}

/// The value sanitization algorithm of `input_type`, applied to `value`.
/// Clean values are borrowed. Only a changed serialization allocates.
fn sanitize(allocator: std.mem.Allocator, instance: *runtime.Instance, input_type: InputType, value: []const u8) !runtime.DOMString {
    switch (input_type) {
        // "Strip newlines from the value."
        .text, .search, .tel, .password => return if (std.mem.indexOfAny(u8, value, "\r\n") == null)
            runtime.DOMString.initInterned(value)
        else
            runtime.DOMString.initOwned(try stripNewlines(allocator, value)),
        // "Strip newlines from the value, then strip leading and trailing
        // ASCII whitespace from the value."
        .url => {
            if (std.mem.indexOfAny(u8, value, "\r\n") == null) return runtime.DOMString.initInterned(trimAsciiWhitespace(value));
            const stripped = try stripNewlines(allocator, value);
            defer allocator.free(stripped);
            return runtime.DOMString.initDupe(allocator, trimAsciiWhitespace(stripped));
        },
        .email => {
            const multiple = hasAttribute(instance, "multiple");
            if (std.mem.indexOfAny(u8, value, "\r\n") == null) {
                if (!multiple) return runtime.DOMString.initInterned(trimAsciiWhitespace(value));
                var clean = true;
                var tokens = std.mem.splitScalar(u8, value, ',');
                while (tokens.next()) |token| {
                    if (trimAsciiWhitespace(token).len != token.len) {
                        clean = false;
                        break;
                    }
                }
                if (clean) return runtime.DOMString.initInterned(value);
            }
            const stripped = try stripNewlines(allocator, value);
            defer allocator.free(stripped);
            if (!multiple) return runtime.DOMString.initDupe(allocator, trimAsciiWhitespace(stripped));
            // multiple: "split on commas, strip leading and trailing ASCII
            // whitespace from each resulting token, if any, and let the
            // element's values be the (possibly empty) resulting list of
            // (possibly empty) tokens, maintaining the original order" - and
            // the value is those values joined with ",".
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(allocator);
            var tokens = std.mem.splitScalar(u8, stripped, ',');
            var first = true;
            while (tokens.next()) |token| {
                if (!first) try out.append(allocator, ',');
                first = false;
                try out.appendSlice(allocator, trimAsciiWhitespace(token));
            }
            return runtime.DOMString.initOwned(try out.toOwnedSlice(allocator));
        },
        // "If the value of the element is not a valid date string, then set
        // it to the empty string instead" - and likewise for the others.
        .date => return runtime.DOMString.initInterned(if (parseDate(value) != null) value else ""),
        .month => return runtime.DOMString.initInterned(if (parseMonth(value) != null) value else ""),
        .week => return runtime.DOMString.initInterned(if (parseWeek(value) != null) value else ""),
        .time => return runtime.DOMString.initInterned(if (parseTime(value) != null) value else ""),
        // "If the value of the element is a valid local date and time string,
        // then set it to a valid normalized local date and time string
        // representing the same date and time; otherwise, set it to the empty
        // string instead."
        .@"datetime-local" => {
            const parsed = parseLocalDateTime(value) orelse return .empty;
            if (isNormalizedLocalDateTime(value, parsed)) return runtime.DOMString.initInterned(value);
            return runtime.DOMString.initOwned(try formatLocalDateTime(allocator, parsed));
        },
        // "If the value of the element is not a valid floating-point number,
        // then set it to the empty string instead."
        .number => return runtime.DOMString.initInterned(if (parseValidFloat(value) != null) value else ""),
        .range => return sanitizeRange(allocator, instance, value),
        // HTML 4.10.5.1.14: update a color well control color.
        .color => return forms.color_values.sanitize(allocator, value, .{
            .alpha = hasAttribute(instance, "alpha"),
            .space = if (std.ascii.eqlIgnoreCase(borrowedAttribute(instance, "colorspace") orelse "", "display-p3")) .display_p3 else .limited_srgb,
        }),
        else => return runtime.DOMString.initInterned(value),
    }
}

/// The Range state's sanitization: "If the value of the element is not a
/// valid floating-point number, then set it to the best representation, as
/// a floating-point number, of the default value" - then the state's
/// underflow, overflow and step mismatch rules, which set the value to the
/// minimum, the maximum, or the nearest allowed step (rounding up on a tie).
fn sanitizeRange(allocator: std.mem.Allocator, instance: *runtime.Instance, value: []const u8) !runtime.DOMString {
    // Blink RangeInputType::SanitizeValue uses Decimal through ClampValue.
    // As in stepValue, retain the original decimal strings until the final
    // serialization: binary64 snapping turns 0.6 into 0.6000000000000001.
    const minimum = numberAttributeForStep(instance, "min") orelse 0;
    const maximum_given = numberAttributeForStep(instance, "max") orelse 100;
    // "The default maximum is 100 ... if the maximum is less than the
    // minimum, the maximum is the minimum."
    const maximum = if (maximum_given < minimum) minimum else maximum_given;
    // "The default value is the minimum plus half the difference between the
    // minimum and the maximum, unless the maximum is less than the minimum,
    // in which case the default value is the minimum."
    const default_value = if (maximum_given < minimum) minimum else minimum + (maximum - minimum) / 2;
    var number: f128 = if (parseValidFloat(value) != null)
        std.fmt.parseFloat(f128, value) catch default_value
    else
        default_value;
    if (number < minimum) number = minimum;
    if (number > maximum) number = maximum;
    if (allowedValueStep(instance, .range)) |allowed_step| {
        const candidate = numberAttributeForStep(instance, "step") orelse allowed_step;
        const step: f128 = if (candidate > 0) candidate else allowed_step;
        const base = numberAttributeForStep(instance, "min") orelse numberAttributeForStep(instance, "value") orelse 0;
        const steps = (number - base) / step;
        if (steps != @floor(steps)) {
            // Decimal half steps can land below the tie after binary128
            // parsing/subtraction/division. Include both operands' scale:
            // a large base can lose low bits even when the quotient is small.
            // Only absorb that arithmetic error, not StepMismatch's much
            // wider validity tolerance; a value below a tie still rounds down.
            const arithmetic_scale = (@abs(number) + @abs(base)) / step + @abs(steps);
            const tolerance = 4 * std.math.floatEps(f128) * @max(1, arithmetic_scale);
            const lower = @floor(steps);
            const nearest = if (steps - lower < 0.5 - tolerance) lower else lower + 1;
            var snapped = base + nearest * step;
            if (snapped > maximum) snapped = alignedStep(maximum, base, step, false);
            if (snapped < minimum) snapped = alignedStep(minimum, base, step, true);
            // A step base outside the range can leave no allowed step
            // inside it. Blink/WebKit ClampValue retain the bounded value
            // then; snapping must never reintroduce underflow/overflow.
            if (snapped >= minimum and snapped <= maximum) number = snapped;
        }
    }
    var buffer: [32]u8 = undefined;
    const serialized = reflection.numberToString(&buffer, @floatCast(number));
    return if (std.mem.eql(u8, value, serialized)) runtime.DOMString.initInterned(value) else runtime.DOMString.initDupe(allocator, serialized);
}

fn isNormalizedLocalDateTime(value: []const u8, parsed: LocalDateTime) bool {
    const separator = std.mem.indexOfScalar(u8, value, 'T') orelse return false;
    const year_end = std.mem.indexOfScalar(u8, value, '-') orelse return false;
    if (year_end > 4 and value[0] == '0') return false;
    const time = value[separator + 1 ..];
    if (parsed.time.millisecond == 0) return time.len == 5;
    if (parsed.time.millisecond % 1000 == 0) return time.len == 8;
    return time.len > 9 and time[time.len - 1] != '0';
}

// ============================================================================
// Microsyntaxes (§ 2.3.4 numbers, § 2.3.5 dates and times)
// ============================================================================

/// "A string is a valid floating-point number if it consists of: optionally,
/// a U+002D HYPHEN-MINUS character (-); one or both of: a series of one or
/// more ASCII digits, then a U+002E FULL STOP character (.) and a series of
/// one or more ASCII digits; optionally, a U+0065 (e) or U+0045 (E),
/// optionally a U+002D (-) or U+002B (+), and a series of one or more ASCII
/// digits." Its value, when finite.
pub fn parseValidFloat(text: []const u8) ?f64 {
    var i: usize = 0;
    if (i < text.len and text[i] == '-') i += 1;
    const integer_start = i;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    const has_integer = i > integer_start;
    var has_fraction = false;
    if (i < text.len and text[i] == '.') {
        i += 1;
        const fraction_start = i;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        if (i == fraction_start) return null;
        has_fraction = true;
    }
    if (!has_integer and !has_fraction) return null;
    if (i < text.len and (text[i] == 'e' or text[i] == 'E')) {
        i += 1;
        if (i < text.len and (text[i] == '-' or text[i] == '+')) i += 1;
        const exponent_start = i;
        while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
        if (i == exponent_start) return null;
    }
    if (i != text.len) return null;
    const number = std.fmt.parseFloat(f64, text) catch return null;
    if (!std.math.isFinite(number)) return null;
    return number;
}

/// "The best representation of the number n as a floating-point number":
/// JavaScript's Number::toString - "1e+21", not the 22 digits `{d}` prints.
fn formatFloat(allocator: std.mem.Allocator, number: f64) ![]u8 {
    var buffer: [32]u8 = undefined;
    return allocator.dupe(u8, reflection.numberToString(&buffer, number));
}

fn parseDigits(text: []const u8) ?u32 {
    if (text.len == 0) return null;
    var n: u32 = 0;
    for (text) |c| {
        if (!std.ascii.isDigit(c)) return null;
        n = std.math.mul(u32, n, 10) catch return null;
        n = std.math.add(u32, n, c - '0') catch return null;
    }
    return n;
}

fn isLeapYear(year: u32) bool {
    return (year % 400 == 0) or (year % 4 == 0 and year % 100 != 0);
}

fn daysInMonth(year: u32, month: u32) u32 {
    return switch (month) {
        1, 3, 5, 7, 8, 10, 12 => 31,
        4, 6, 9, 11 => 30,
        2 => if (isLeapYear(year)) 29 else 28,
        else => 0,
    };
}

const YearMonth = struct { year: u32, month: u32 };

/// "Parse a month component": four or more ASCII digits, a year greater
/// than zero; "-"; two digits, a month 1-12. Returns the rest.
fn parseMonthComponent(text: []const u8) ?struct { value: YearMonth, rest: []const u8 } {
    var i: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    if (i < 4) return null;
    const year = parseDigits(text[0..i]) orelse return null;
    if (year == 0) return null;
    if (i >= text.len or text[i] != '-') return null;
    if (text.len < i + 3) return null;
    const month_text = text[i + 1 .. i + 3];
    if (!std.ascii.isDigit(month_text[0]) or !std.ascii.isDigit(month_text[1])) return null;
    const month = parseDigits(month_text) orelse return null;
    if (month < 1 or month > 12) return null;
    return .{ .value = .{ .year = year, .month = month }, .rest = text[i + 3 ..] };
}

/// A valid month string: a month component and nothing else.
pub fn parseMonth(text: []const u8) ?YearMonth {
    const parsed = parseMonthComponent(text) orelse return null;
    if (parsed.rest.len != 0) return null;
    return parsed.value;
}

pub const Date = struct { year: u32, month: u32, day: u32 };

fn parseDateComponent(text: []const u8) ?struct { value: Date, rest: []const u8 } {
    const month = parseMonthComponent(text) orelse return null;
    const rest = month.rest;
    if (rest.len < 3 or rest[0] != '-' or !std.ascii.isDigit(rest[1]) or !std.ascii.isDigit(rest[2])) return null;
    const day = parseDigits(rest[1..3]) orelse return null;
    if (day < 1 or day > daysInMonth(month.value.year, month.value.month)) return null;
    return .{ .value = .{ .year = month.value.year, .month = month.value.month, .day = day }, .rest = rest[3..] };
}

/// A valid date string.
pub fn parseDate(text: []const u8) ?Date {
    const parsed = parseDateComponent(text) orelse return null;
    if (parsed.rest.len != 0) return null;
    return parsed.value;
}

/// A time: hours, minutes and milliseconds of the minute.
pub const Time = struct { hour: u32, minute: u32, millisecond: u32 };

/// "Parse a time component": HH ":" MM, optionally ":" SS, optionally "."
/// and one to three digits (a longer fraction is not a valid time string).
fn parseTimeComponent(text: []const u8) ?struct { value: Time, rest: []const u8 } {
    if (text.len < 5 or text[2] != ':') return null;
    if (!std.ascii.isDigit(text[0]) or !std.ascii.isDigit(text[1]) or !std.ascii.isDigit(text[3]) or !std.ascii.isDigit(text[4])) return null;
    const hour = parseDigits(text[0..2]) orelse return null;
    const minute = parseDigits(text[3..5]) orelse return null;
    if (hour > 23 or minute > 59) return null;
    var rest = text[5..];
    var millisecond: u32 = 0;
    if (rest.len > 0 and rest[0] == ':') {
        if (rest.len < 3 or !std.ascii.isDigit(rest[1]) or !std.ascii.isDigit(rest[2])) return null;
        const second = parseDigits(rest[1..3]) orelse return null;
        if (second > 59) return null;
        millisecond = second * 1000;
        rest = rest[3..];
        if (rest.len > 0 and rest[0] == '.') {
            var i: usize = 1;
            while (i < rest.len and std.ascii.isDigit(rest[i])) i += 1;
            const digits = rest[1..i];
            if (digits.len == 0 or digits.len > 3) return null;
            var fraction = parseDigits(digits) orelse return null;
            var scale = digits.len;
            while (scale < 3) : (scale += 1) fraction *= 10;
            millisecond += fraction;
            rest = rest[i..];
        }
    }
    return .{ .value = .{ .hour = hour, .minute = minute, .millisecond = millisecond }, .rest = rest };
}

/// A valid time string.
pub fn parseTime(text: []const u8) ?Time {
    const parsed = parseTimeComponent(text) orelse return null;
    if (parsed.rest.len != 0) return null;
    return parsed.value;
}

pub const LocalDateTime = struct { date: Date, time: Time };

/// A valid local date and time string: a date, "T" or a space, a time.
pub fn parseLocalDateTime(text: []const u8) ?LocalDateTime {
    const date = parseDateComponent(text) orelse return null;
    const rest = date.rest;
    if (rest.len == 0 or (rest[0] != 'T' and rest[0] != ' ')) return null;
    const time = parseTime(rest[1..]) orelse return null;
    return .{ .date = date.value, .time = time };
}

const YearWeek = struct { year: u32, week: u32 };

/// The number of ISO weeks in `year`: 53 when 1 January is a Thursday, or a
/// Wednesday in a leap year.
fn weeksInYear(year: u32) u32 {
    const jan1 = weekdayOf(year, 1, 1); // 0 = Monday
    if (jan1 == 3 or (jan1 == 2 and isLeapYear(year))) return 53;
    return 52;
}

/// A valid week string: four or more digits (a year above zero), "-W", two
/// digits (a week 1 to the year's week count).
pub fn parseWeek(text: []const u8) ?YearWeek {
    var i: usize = 0;
    while (i < text.len and std.ascii.isDigit(text[i])) i += 1;
    if (i < 4) return null;
    const year = parseDigits(text[0..i]) orelse return null;
    if (year == 0) return null;
    const rest = text[i..];
    if (rest.len != 4 or rest[0] != '-' or rest[1] != 'W') return null;
    if (!std.ascii.isDigit(rest[2]) or !std.ascii.isDigit(rest[3])) return null;
    const week = parseDigits(rest[2..4]) orelse return null;
    if (week < 1 or week > weeksInYear(year)) return null;
    return .{ .year = year, .week = week };
}

/// Days from 1970-01-01 to the given proleptic Gregorian date.
fn daysFromCivil(year_given: u32, month: u32, day: u32) i64 {
    // Howard Hinnant's days_from_civil.
    const y: i64 = @as(i64, year_given) - @as(i64, if (month <= 2) 1 else 0);
    const era: i64 = @divFloor(y, 400);
    const yoe: i64 = y - era * 400;
    const m: i64 = month;
    const doy: i64 = @divFloor(153 * (if (m > 2) m - 3 else m + 9) + 2, 5) + @as(i64, day) - 1;
    const doe: i64 = yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy;
    return era * 146097 + doe - 719468;
}

/// The date `days` after 1970-01-01.
fn civilFromDays(days: i64) Date {
    const z = days + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const d = doy - @divFloor(153 * mp + 2, 5) + 1;
    const m = if (mp < 10) mp + 3 else mp - 9;
    const y = yoe + era * 400 + @as(i64, if (m <= 2) 1 else 0);
    return .{ .year = @intCast(@max(y, 0)), .month = @intCast(m), .day = @intCast(d) };
}

/// Monday = 0 ... Sunday = 6.
fn weekdayOf(year: u32, month: u32, day: u32) u32 {
    const days = daysFromCivil(year, month, day);
    // 1970-01-01 was a Thursday (3).
    return @intCast(@mod(days + 3, 7));
}

const ms_per_day: f64 = 86_400_000;
const ms_per_week: f64 = 604_800_000;

/// "The algorithm to convert a string to a number" of `input_type`, or null
/// (an error).
fn stringToNumber(input_type: InputType, text: []const u8) ?f64 {
    return switch (input_type) {
        .number, .range => parseValidFloat(text),
        // Milliseconds from midnight 1970-01-01 UTC to midnight of the date.
        .date => blk: {
            const d = parseDate(text) orelse break :blk null;
            break :blk @as(f64, @floatFromInt(daysFromCivil(d.year, d.month, d.day))) * ms_per_day;
        },
        // Months from 1970-01.
        .month => blk: {
            const m = parseMonth(text) orelse break :blk null;
            break :blk (@as(f64, @floatFromInt(m.year)) - 1970) * 12 + @as(f64, @floatFromInt(m.month)) - 1;
        },
        // Milliseconds from midnight 1970-01-01 UTC to midnight on the
        // Monday of the week.
        .week => blk: {
            const w = parseWeek(text) orelse break :blk null;
            // The Monday of ISO week 1 is the Monday on or before 4 January.
            const jan4 = daysFromCivil(w.year, 1, 4);
            const monday = jan4 - @as(i64, weekdayOf(w.year, 1, 4));
            break :blk @as(f64, @floatFromInt(monday + (@as(i64, w.week) - 1) * 7)) * ms_per_day;
        },
        // Milliseconds from midnight.
        .time => blk: {
            const t = parseTime(text) orelse break :blk null;
            break :blk @as(f64, @floatFromInt(t.hour * 3_600_000 + t.minute * 60_000 + t.millisecond));
        },
        // Milliseconds from midnight 1970-01-01 to the date and time.
        .@"datetime-local" => blk: {
            const dt = parseLocalDateTime(text) orelse break :blk null;
            const day = @as(f64, @floatFromInt(daysFromCivil(dt.date.year, dt.date.month, dt.date.day))) * ms_per_day;
            break :blk day + @as(f64, @floatFromInt(dt.time.hour * 3_600_000 + dt.time.minute * 60_000 + dt.time.millisecond));
        },
        else => null,
    };
}

/// A time in its shortest valid form: HH:MM, then :SS if the seconds or
/// milliseconds are not zero, then .sss (trailing zeros dropped) if the
/// milliseconds are not.
fn appendTime(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, time: Time) !void {
    const seconds = time.millisecond / 1000;
    const millis = time.millisecond % 1000;
    try out.print(allocator, "{d:0>2}:{d:0>2}", .{ time.hour, time.minute });
    if (seconds == 0 and millis == 0) return;
    try out.print(allocator, ":{d:0>2}", .{seconds});
    if (millis == 0) return;
    var buffer: [3]u8 = undefined;
    _ = std.fmt.bufPrint(&buffer, "{d:0>3}", .{millis}) catch return;
    var len: usize = 3;
    while (len > 1 and buffer[len - 1] == '0') len -= 1;
    try out.append(allocator, '.');
    try out.appendSlice(allocator, buffer[0..len]);
}

fn appendDate(out: *std.ArrayListUnmanaged(u8), allocator: std.mem.Allocator, date: Date) !void {
    try out.print(allocator, "{d:0>4}-{d:0>2}-{d:0>2}", .{ date.year, date.month, date.day });
}

/// "A valid normalized local date and time string": the date, "T", and the
/// time in its shortest form.
fn formatLocalDateTime(allocator: std.mem.Allocator, value: LocalDateTime) ![]u8 {
    var out: std.ArrayListUnmanaged(u8) = .empty;
    errdefer out.deinit(allocator);
    try appendDate(&out, allocator, value.date);
    try out.append(allocator, 'T');
    try appendTime(&out, allocator, value.time);
    return out.toOwnedSlice(allocator);
}

/// The largest magnitude of an ECMAScript time value, in milliseconds either
/// side of the epoch (ECMA-262 21.4.1.1, "Time Values and Time Range").
const max_time_value: f64 = 8.64e15;

/// The last date that time range reaches, +275760-09-13.
const max_date: Date = .{ .year = 275760, .month = 9, .day = 13 };

/// Whether a valid date string can represent `date`: its year is "four or
/// more ASCII digits, representing year, where year > 0", and it lies within
/// the time range - HTML leaves the upper limit to the implementation, and
/// this is the one a Date (and Chromium's DateComponents) has.
fn dateRepresentable(date: Date) bool {
    if (date.year < 1) return false;
    if (date.year != max_date.year) return date.year < max_date.year;
    if (date.month != max_date.month) return date.month < max_date.month;
    return date.day <= max_date.day;
}

/// The date `number` milliseconds after 1970-01-01T00:00Z, and the
/// milliseconds into that day - or null when the number is outside the time
/// range or its date has no valid date string. Range-checked as a float first:
/// a number beyond the range of i64 is a safety panic in `@intFromFloat`
/// (input-valueasnumber.html sets 2.7343337071894478e26).
fn dateOfTimeValue(number: f64) ?struct { date: Date, day_ms: i64 } {
    if (!std.math.isFinite(number) or @abs(number) > max_time_value) return null;
    const total: i64 = @intFromFloat(@floor(number));
    const date = civilFromDays(@divFloor(total, 86_400_000));
    if (!dateRepresentable(date)) return null;
    return .{ .date = date, .day_ms = @mod(total, 86_400_000) };
}

/// A time of day from a millisecond count in [0, 86 400 000).
fn timeOfDay(ms: i64) Time {
    return .{
        .hour = @intCast(@divFloor(ms, 3_600_000)),
        .minute = @intCast(@divFloor(@mod(ms, 3_600_000), 60_000)),
        .millisecond = @intCast(@mod(ms, 60_000)),
    };
}

/// "The algorithm to convert a number to a string" of `input_type`. Where no
/// valid string represents the number (a date outside the representable
/// range) the answer is the empty string: the value sanitization algorithm
/// would make any invalid value that, and the valueAsNumber setter then sets
/// the value to it, as browsers do.
fn numberToString(allocator: std.mem.Allocator, input_type: InputType, number: f64) ![]u8 {
    switch (input_type) {
        .number, .range => return formatFloat(allocator, number),
        .date => {
            // "a valid date string that represents the date that, in UTC, is
            // current input milliseconds after midnight UTC on the morning of
            // 1970-01-01".
            const at = dateOfTimeValue(number) orelse return allocator.dupe(u8, "");
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(allocator);
            try appendDate(&out, allocator, at.date);
            return out.toOwnedSlice(allocator);
        },
        .month => {
            // "a valid month string that represents the month that has input
            // months between it and January 1970". Checked as a float, then
            // against the representable years.
            if (!std.math.isFinite(number)) return allocator.dupe(u8, "");
            const months_f = @floor(number);
            const max_months: f64 = @floatFromInt((@as(i64, max_date.year) - 1970) * 12 + max_date.month - 1);
            const min_months: f64 = @floatFromInt((1 - 1970) * 12);
            if (months_f < min_months or months_f > max_months) return allocator.dupe(u8, "");
            const months: i64 = @intFromFloat(months_f);
            const year = 1970 + @divFloor(months, 12);
            const month = @mod(months, 12) + 1;
            return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}", .{ @as(u64, @intCast(year)), @as(u64, @intCast(month)) });
        },
        .week => {
            // "a valid week string that represents the week that, in UTC, is
            // current input milliseconds after midnight UTC on the morning of
            // 1970-01-01".
            const at = dateOfTimeValue(number) orelse return allocator.dupe(u8, "");
            const days = daysFromCivil(at.date.year, at.date.month, at.date.day);
            // The ISO week of the date: the week of its Thursday.
            const weekday: i64 = @mod(days + 3, 7);
            const thursday = civilFromDays(days - weekday + 3);
            if (!dateRepresentable(thursday)) return allocator.dupe(u8, "");
            const jan4 = daysFromCivil(thursday.year, 1, 4);
            const week1_monday = jan4 - @as(i64, weekdayOf(thursday.year, 1, 4));
            const week = @divFloor(days - weekday - week1_monday, 7) + 1;
            return std.fmt.allocPrint(allocator, "{d:0>4}-W{d:0>2}", .{ thursday.year, @as(u64, @intCast(week)) });
        },
        .time => {
            // "a valid time string that represents the time that is input
            // milliseconds after midnight on a day with no time changes": only
            // the number modulo one day matters, however large. Reduced as a
            // float - exact for the integer floor(number) - so it fits a u32.
            if (!std.math.isFinite(number)) return allocator.dupe(u8, "");
            const ms: i64 = @intFromFloat(@mod(@floor(number), ms_per_day));
            var out: std.ArrayListUnmanaged(u8) = .empty;
            errdefer out.deinit(allocator);
            try appendTime(&out, allocator, timeOfDay(ms));
            return out.toOwnedSlice(allocator);
        },
        .@"datetime-local" => {
            // "a valid normalized local date and time string that represents
            // the date and time that is input milliseconds after midnight on
            // the morning of 1970-01-01".
            const at = dateOfTimeValue(number) orelse return allocator.dupe(u8, "");
            return formatLocalDateTime(allocator, .{ .date = at.date, .time = timeOfDay(at.day_ms) });
        },
        else => return allocator.dupe(u8, ""),
    }
}

/// An attribute parsed with the type's string-to-number algorithm, or null.
fn numberAttribute(instance: *runtime.Instance, input_type: InputType, comptime name: []const u8) ?f64 {
    const value = borrowedAttribute(instance, name) orelse return null;
    return stringToNumber(input_type, value);
}

/// "The element's minimum": the min attribute, or the Range state's
/// default minimum 0.
fn minimumOf(instance: *runtime.Instance, input_type: InputType) ?f64 {
    if (numberAttribute(instance, input_type, "min")) |m| return m;
    return if (input_type == .range) 0 else null;
}

/// "The element's maximum": the max attribute, or the Range state's default
/// maximum 100 (the minimum when that is greater).
fn maximumOf(instance: *runtime.Instance, input_type: InputType) ?f64 {
    if (numberAttribute(instance, input_type, "max")) |m| return m;
    if (input_type != .range) return null;
    const minimum = minimumOf(instance, input_type) orelse 0;
    return if (100 < minimum) minimum else 100;
}

/// HTML 4.10.5.3.7: the owner determines whether either bound is defined.
fn hasRangeLimitations(instance: *runtime.Instance) bool {
    const input_type = typeOf(instance);
    return input_type.numeric() and (minimumOf(instance, input_type) != null or maximumOf(instance, input_type) != null);
}

/// Each state's default step and step scale factor.
fn stepDefaults(input_type: InputType) struct { step: f64, scale: f64 } {
    return switch (input_type) {
        .date => .{ .step = 1, .scale = ms_per_day },
        .month => .{ .step = 1, .scale = 1 },
        .week => .{ .step = 1, .scale = ms_per_week },
        .time, .@"datetime-local" => .{ .step = 60, .scale = 1000 },
        else => .{ .step = 1, .scale = 1 },
    };
}

/// § 4.10.5.3.8 "The allowed value step": the step attribute parsed as a
/// valid floating-point number greater than zero (else the default step),
/// times the step scale factor; null when step is "any".
fn allowedValueStep(instance: *runtime.Instance, input_type: InputType) ?f64 {
    const defaults = stepDefaults(input_type);
    const value = borrowedAttribute(instance, "step") orelse return defaults.step * defaults.scale;
    if (std.ascii.eqlIgnoreCase(value, "any")) return null;
    const parsed = parseValidFloat(value) orelse return defaults.step * defaults.scale;
    if (parsed <= 0) return defaults.step * defaults.scale;
    return parsed * defaults.scale;
}

/// "The step base": the min attribute's number, else the value attribute's,
/// else the state's default step base (the Week state's is −259,200,000,
/// the Monday of 1970-W01), else zero.
fn stepBase(instance: *runtime.Instance, input_type: InputType) f64 {
    if (numberAttribute(instance, input_type, "min")) |m| return m;
    if (numberAttribute(instance, input_type, "value")) |v| return v;
    if (input_type == .week) return -259_200_000;
    return 0;
}

fn isIntegral(value: f64) bool {
    return @abs(value - @round(value)) < 1e-9;
}

fn numericStepMismatch(instance: *runtime.Instance, value: []const u8, fallback_step: f64) bool {
    // Keep decimal input precision through the remainder calculation, as
    // Blink and WebKit do with Decimal. f128 has enough spare mantissa bits
    // for their 2^53 quotient cutoff and 2^-24 relative-step tolerance.
    const number = std.fmt.parseFloat(f128, value) catch return false;
    const base = numberAttributeForStep(instance, "min") orelse numberAttributeForStep(instance, "value") orelse 0;
    var step: f128 = fallback_step;
    if (borrowedAttribute(instance, "step")) |text| {
        if (parseValidFloat(text)) |parsed| {
            if (parsed > 0) step = std.fmt.parseFloat(f128, text) catch step;
        }
    }
    return forms.numericStepMismatch(number, base, step);
}

fn numberAttributeForStep(instance: *runtime.Instance, comptime name: []const u8) ?f128 {
    const text = borrowedAttribute(instance, name) orelse return null;
    if (parseValidFloat(text) == null) return null;
    return std.fmt.parseFloat(f128, text) catch null;
}

/// § 4.10.5.4 stepUp(n) / stepDown(n).
fn stepValue(instance: *runtime.Instance, n: i32, comptime up: bool) !void {
    const input_type = typeOf(instance);
    // 1. The method does not apply: InvalidStateError.
    if (!input_type.numeric()) return error.InvalidStateError;
    // 2. No allowed value step: InvalidStateError.
    const allowed_step = allowedValueStep(instance, input_type) orelse return error.InvalidStateError;
    // Browsers use the SIGNED count (Blink InputType::ApplyStep; WebKit applyStep).
    // 3-10.
    const result = try stepped(instance, input_type, allowed_step, if (up) @as(i64, n) else -@as(i64, n)) orelse return;
    // 11-12. Set the value to its string.
    const text = try numberToString(instance.ctx.allocator, input_type, result);
    defer instance.ctx.allocator.free(text);
    try set_value(instance, runtime.DOMString.initInterned(text));
}

/// What a user's key makes of a number, one step up or down (HTML 4.10.5.1.12 leaves the
/// control to the user agent): the caller's to end. Null where the number stays what it is.
/// The values are those of the two methods, as in Firefox: Chrome's `applyStep` comes to a
/// bound that is off the steps first, and takes a number out of an empty range.
fn steppedValue(instance: *runtime.Instance, up: bool) anyerror!?runtime.DOMString {
    const input_type = typeOf(instance);
    if (input_type != .number) return null;
    const result = try stepped(instance, input_type, allowedValueStep(instance, input_type), if (up) 1 else -1) orelse return null;
    const allocator = instance.ctx.allocator;
    const current = try currentValue(instance);
    defer allocator.free(current);
    if (stringToNumber(input_type, current)) |number| if (number == result) return null;
    const text = try numberToString(allocator, input_type, result);
    defer allocator.free(text);
    return try runtime.DOMString.initDupe(allocator, text);
}

/// The value after `count` steps up, or down where it is negative: steps 3 to 10 of the two
/// methods, null where one of them returns. `allowed_step` is null for `step=any`, which
/// has none and which the methods refuse: a user's key goes on by 1 from where the number is.
fn stepped(instance: *runtime.Instance, input_type: InputType, allowed_step: ?f64, count: i64) !?f64 {
    const allocator = instance.ctx.allocator;
    const decimal = input_type == .number or input_type == .range;
    // Blink/WebKit use Decimal for ApplyStep. Keep the original decimal
    // strings in f128 through the arithmetic, narrowing only for the
    // state's final number-to-string conversion (as for stepMismatch).
    const step: f128 = blk: {
        const allowed = allowed_step orelse break :blk 1;
        if (!decimal) break :blk allowed;
        const candidate = numberAttributeForStep(instance, "step") orelse break :blk allowed;
        break :blk if (candidate > 0) candidate else allowed;
    };
    const minimum: ?f128 = if (minimumOf(instance, input_type)) |value|
        (if (decimal) numberAttributeForStep(instance, "min") orelse value else value)
    else
        null;
    const maximum: ?f128 = if (maximumOf(instance, input_type)) |value|
        (if (decimal) numberAttributeForStep(instance, "max") orelse value else value)
    else
        null;
    // What the steps are counted from; null where every number is one.
    const steps_from: ?f128 = if (allowed_step == null)
        null
    else if (decimal)
        numberAttributeForStep(instance, "min") orelse numberAttributeForStep(instance, "value") orelse 0
    else
        stepBase(instance, input_type);
    if (minimum != null and maximum != null) {
        // 3. A minimum greater than the maximum: nothing.
        if (minimum.? > maximum.?) return null;
        // 4. No allowed value between them: nothing.
        if (steps_from) |base| if (alignedStep(minimum.?, base, step, true) > maximum.?) return null;
    }
    // 5. The value as a number, or zero.
    const current = try currentValue(instance);
    defer allocator.free(current);
    const current_number = stringToNumber(input_type, current);
    var value: f128 = if (current_number) |number|
        (if (decimal) std.fmt.parseFloat(f128, current) catch number else number)
    else
        0;
    // 6.
    const before = value;
    // 7: browsers count an off-step snap as the first requested step.
    // This differs from the text's method-name direction / one-snap branch.
    var left = count;
    const mismatch = if (steps_from) |base| forms.numericStepMismatch(value, base, step) else false;
    if (mismatch and left != 0) {
        value = alignedStep(value, steps_from.?, step, left > 0);
        left += if (left < 0) @as(i64, 1) else -1;
    }
    value += step * @as(f128, @floatFromInt(left));
    if (steps_from) |base| if (!mismatch or count != 0) {
        value = base + @round((value - base) / step) * step;
    };
    // 8. Below the minimum: the smallest step at or above it.
    if (minimum) |min| {
        if (value < min) value = if (steps_from) |base| alignedStep(min, base, step, true) else min;
    }
    // 9. Above the maximum: the largest step at or below it.
    if (maximum) |max| {
        if (value > max) value = if (steps_from) |base| alignedStep(max, base, step, false) else max;
    }
    // 10. Moving the wrong way: nothing, unless step 5 replaced an invalid
    // value with zero. Chrome/Firefox allow that initial bound clamp;
    // Safari does not (input-stepdown-02, wpt.fyi 0f26972422). No newer
    // spec change: use the majority, as Blink ApplyStep(current_was_invalid).
    // Use the requested direction even when an off-step snap consumed the
    // last step. The remaining count may already be zero.
    if (current_number != null and ((count < 0 and value > before) or (count > 0 and value < before))) return null;
    const result: f64 = @floatCast(value);
    return if (std.math.isFinite(result)) result else null;
}

fn alignedStep(value: f128, base: f128, step: f128, up: bool) f128 {
    const quotient = (value - base) / step;
    const integral = if (!forms.numericStepMismatch(value, base, step))
        @round(quotient)
    else if (up)
        @ceil(quotient)
    else
        @floor(quotient);
    return base + integral * step;
}

/// Operation: stepUp
pub fn call_stepUp(instance: *runtime.Instance, n: webidl.Opt(i32)) anyerror!void {
    try stepValue(instance, n.getOrDefault(1), true);
}

/// Operation: stepDown
pub fn call_stepDown(instance: *runtime.Instance, n: webidl.Opt(i32)) anyerror!void {
    try stepValue(instance, n.getOrDefault(1), false);
}

/// Getter for valueAsNumber: the value converted by the state's
/// string-to-number algorithm, or NaN (also where it does not apply).
pub fn get_valueAsNumber(instance: *runtime.Instance) anyerror!f64 {
    const input_type = typeOf(instance);
    if (!input_type.numeric()) return std.math.nan(f64);
    const current = try currentValue(instance);
    defer instance.ctx.allocator.free(current);
    return stringToNumber(input_type, current) orelse std.math.nan(f64);
}

/// Setter for valueAsNumber: "1. If the given value is infinite, throw a
/// TypeError. 2. If the attribute does not apply, throw an
/// InvalidStateError. 3. If the given value is NaN, set the value to the
/// empty string. 4. Otherwise, set the value to the number converted to a
/// string."
pub fn set_valueAsNumber(instance: *runtime.Instance, value: f64) anyerror!void {
    if (std.math.isInf(value)) return error.TypeError;
    const input_type = typeOf(instance);
    if (!input_type.numeric()) return error.InvalidStateError;
    if (std.math.isNan(value)) return set_value(instance, runtime.DOMString.initEmpty());
    const text = try numberToString(instance.ctx.allocator, input_type, value);
    defer instance.ctx.allocator.free(text);
    try set_value(instance, runtime.DOMString.initInterned(text));
}

// ============================================================================
// Reflected and derived attributes
// ============================================================================

/// Getter for autocomplete
pub fn get_autocomplete(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return autofill.idlValue(instance, if (typeOf(instance) == .hidden) .anchor else .expectation);
}

/// Getter for checked: the element's checkedness.
pub fn get_checked(instance: *runtime.Instance) anyerror!bool {
    return isChecked(instance);
}

/// `checked` and `indeterminate`, direct members.
pub fn direct_checked(element: *const dom.NodeBase) bool {
    return isChecked(element.instance());
}

pub fn direct_indeterminate(element: *const dom.NodeBase) bool {
    return stateOf(element.instance()).indeterminate;
}

/// Setter for checked: "set the element's checkedness to the new value and
/// set the element's dirty checkedness flag to true".
pub fn set_checked(instance: *runtime.Instance, value: bool) anyerror!void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    internal.dirty_checkedness = true;
    setCheckedness(instance, value);
}

/// `set_checked`, a direct member (codegen's direct_members.zig): nothing is told of it but the styles that read the state, and
/// they run no script.
pub fn direct_set_checked(element: *dom.NodeBase, value: bool) error{AskGeneric}!void {
    const instance = element.instance();
    const internal = getInternal(instance) orelse return error.AskGeneric;
    internal.dirty_checkedness = true;
    setCheckednessOf(instance, internal, value);
}

/// Getter for indeterminate
pub fn get_indeterminate(instance: *runtime.Instance) anyerror!bool {
    return stateOf(instance).indeterminate;
}

/// Setter for indeterminate
pub fn set_indeterminate(instance: *runtime.Instance, value: bool) anyerror!void {
    if (stateOf(instance).indeterminate != value) {
        (getInternal(instance) orelse return error.InvalidState).indeterminate = value;
        dom.style.dynamicStateChanged(instance);
    }
}

/// Getter for colorSpace
pub fn get_colorSpace(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // HTML 4.10.5.1.14: limited to known values; both defaults are sRGB.
    const value = attribute(instance, "colorspace") orelse return runtime.DOMString.initInterned("limited-srgb");
    defer instance.ctx.allocator.free(value);
    return runtime.DOMString.initInterned(if (std.ascii.eqlIgnoreCase(value, "display-p3")) "display-p3" else "limited-srgb");
}

/// form: the element's form owner. A direct member (codegen direct_members.zig) and nothing more.
pub fn direct_form(element: *const dom.NodeBase) ?*const dom.NodeBase {
    return form_associated.formOwnerOf(element);
}

/// Getter for files
pub fn get_files(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    // HTML 4.10.5.4: a stable FileList while the selected files do not change.
    if (typeOf(instance) != .file) return null;
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (liveFiles(internal)) |files| return files;
    const files = try interfaces.FileList.init(instance.ctx.allocator, instance.ctx);
    dropFiles(instance, internal);
    const rest = internal.restOf() catch |err| {
        runtime.gc.releaseOwned(files);
        return err;
    };
    // The edge before the input names it (lane traceerr1): a list named with
    // no edge would be handed out again and freed by a collection.
    if (instance.ctx.hasEngine()) {
        @import("engine").traceChildChecked(instance, files, .{ .name = "files" }) catch |err| {
            runtime.gc.releaseOwned(files);
            return err;
        };
        rest.files_traced = true;
    }
    rest.selected_files = files;
    rest.selected_files_generation = runtime.SlabAllocator.generationOf(files);
    rest.selected_files_realm = files.ctx;
    rest.files_made_here = true;
    return files;
}

/// A URL attribute with the document URL as its fallback: "on getting, when
/// the content attribute is missing or its value is the empty string, the
/// element's node document's URL must be returned instead."
fn urlAttributeOrDocumentUrl(instance: *runtime.Instance, comptime name: []const u8) anyerror!runtime.USVString {
    if (attribute(instance, name)) |value| {
        defer instance.ctx.allocator.free(value);
        if (value.len > 0) return reflection.get(runtime.USVString, instance, .{ .name = name, .url = true });
    }
    const document = (try interfaces.Node.get_ownerDocument(instance)) orelse return try instance.ctx.allocator.dupe(u8, "");
    return interfaces.Document.get_URL(document);
}

/// Getter for formAction
pub fn get_formAction(instance: *runtime.Instance) anyerror!runtime.USVString {
    return urlAttributeOrDocumentUrl(instance, "formaction");
}

/// An enumerated attribute limited to only known values with no missing
/// value default: its keyword, `invalid` for an unknown value, "" when
/// absent.
fn enumeratedNoMissingDefault(instance: *runtime.Instance, comptime name: []const u8, comptime known: []const []const u8, comptime invalid: []const u8) runtime.DOMString {
    const value = attribute(instance, name) orelse return runtime.DOMString.initEmpty();
    defer instance.ctx.allocator.free(value);
    inline for (known) |candidate| {
        if (std.ascii.eqlIgnoreCase(value, candidate)) return runtime.DOMString.initInterned(candidate);
    }
    return runtime.DOMString.initInterned(invalid);
}

/// Getter for formEnctype: formenctype, limited to only known values; its
/// invalid value default is application/x-www-form-urlencoded, and it has no
/// missing value default.
pub fn get_formEnctype(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return enumeratedNoMissingDefault(instance, "formenctype", &.{ "application/x-www-form-urlencoded", "multipart/form-data", "text/plain" }, "application/x-www-form-urlencoded");
}

/// Getter for formMethod: formmethod, limited to only known values; its
/// invalid value default is GET, and it has no missing value default.
pub fn get_formMethod(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return enumeratedNoMissingDefault(instance, "formmethod", &.{ "get", "post", "dialog" }, "get");
}

/// Setter for formEnctype
pub fn set_formEnctype(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("formenctype"), .{ .domstring = value });
}

/// Setter for formMethod
pub fn set_formMethod(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("formmethod"), .{ .domstring = value });
}

/// HTML 4.10.5.3.10: dimensions of an Image Button, otherwise zero.
pub fn get_height(instance: *runtime.Instance) anyerror!u32 {
    return imageDimension(instance, .height);
}

/// Getter for width: as height.
pub fn get_width(instance: *runtime.Instance) anyerror!u32 {
    return imageDimension(instance, .width);
}

/// "Determine the dimensions" of an image button, as of an img (HTMLImageElement `renderedSize`).
fn imageDimension(instance: *runtime.Instance, comptime side: enum { width, height }) u32 {
    if (typeOf(instance) != .image) return 0;
    // 1. "If the element is being rendered": the size of its content box, the renderer's.
    if (@import("html").layout_reads.contentBox(instance)) |box| {
        const value = @field(box.content, @tagName(side)) / @import("dom").zoom.used(instance);
        return if (value > 0) std.math.lossyCast(u32, @round(value)) else 0;
    }
    // 2. Its attribute, parsed "using the rules for parsing non-negative integers".
    if (borrowedAttribute(instance, @tagName(side))) |text| if (reflection.parseNonNegativeInteger(text)) |parsed| return @intCast(@min(parsed, std.math.maxInt(u32)));
    // 3 and 4. Its natural size, and 0 with no image.
    const picture = pictureOf(instance) orelse return 0;
    return @field(picture, @tagName(side));
}

/// Getter for list
pub fn get_list(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    // HTML 4.10.5.3.9: only the states to which list applies have a
    // suggestions source. Resolve the FIRST matching ID in this tree.
    switch (typeOf(instance)) {
        .text, .search, .url, .tel, .email, .date, .month, .week, .time, .@"datetime-local", .number, .range, .color => {},
        else => return null,
    }
    const data = dom.element_data.of(instance) orelse return null;
    const list = dom.element_data.getAttributeByNamespaceAndLocalName(data, null, "list") orelse return null;
    const source = form_associated.firstElementWithId(form_associated.rootOf(instance), list.value) orelse return null;
    return if (source.stateAs(interfaces.HTMLDataListElement.State) != null) source else null;
}

/// Getter for size: its default and its limit are prose, which the IDL's [Reflect] does not say.
pub fn get_size(instance: *runtime.Instance) anyerror!u32 {
    return reflection.get(u32, instance, size_reflection);
}

pub const direct_size = reflection.Direct(u32, size_reflection).read;

/// Setter for size
// own setter: a size is limited to positive numbers and has a default (`size_reflection`; HTML 4.10.5.3.2)
pub fn set_size(instance: *runtime.Instance, value: u32) anyerror!void {
    return reflection.set(u32, instance, size_reflection, value);
}

/// Getter for type: reflects the type attribute, limited to only known
/// values - its state's keyword.
pub fn get_type(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initInterned(typeOf(instance).keyword());
}

/// Setter for type
pub fn set_type(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    // Setting writes the attribute VERBATIM; only the getter canonicalises.
    // `el.type = "NONSENSE"` leaves type="NONSENSE" in the markup while
    // `el.type` reads back "text". The type change steps run from the
    // attribute change.
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("type"), .{ .domstring = value });
}

/// The same, a direct member (codegen direct_members.zig).
pub fn direct_set_type(element: *dom.NodeBase, value: *dom.CallText) error{AskGeneric}!void {
    return dom.element_attributes.setDirectly(element, comptime dom.attribute_names.comptimeLocalId("type"), value);
}

/// Getter for valueAsDate
pub fn get_valueAsDate(instance: *runtime.Instance) anyerror!?runtime.JSValue {
    // HTML 4.10.5.4: only Date, Month, Week and Time supply this conversion.
    const input_type = typeOf(instance);
    switch (input_type) {
        .date, .month, .week, .time => {},
        else => return null,
    }
    const value = try currentValue(instance);
    defer instance.ctx.allocator.free(value);
    const milliseconds = if (input_type == .month) blk: {
        // Month's number conversion counts months, but its Date conversion
        // is midnight UTC on the first day of the month (4.10.5.1.8).
        const month = parseMonth(value) orelse return null;
        break :blk @as(f64, @floatFromInt(daysFromCivil(month.year, month.month, 1))) * ms_per_day;
    } else stringToNumber(input_type, value) orelse return null;
    const engine = @import("engine");
    return (try engine.createDate(engine.currentRealm() orelse instance.ctx, milliseconds)).take();
}

/// Setter for valueAsDate
pub fn set_valueAsDate(instance: *runtime.Instance, value: ?runtime.JSValue) anyerror!void {
    // HTML 4.10.5.4: applicability precedes the Date brand check; null and
    // an invalid Date clear the value. Read [[DateValue]], never user methods.
    const input_type = typeOf(instance);
    switch (input_type) {
        .date, .month, .week, .time => {},
        else => return error.InvalidStateError,
    }
    const engine = @import("engine");
    const milliseconds = if (value) |given|
        engine.thisTimeValue(engine.currentRealm() orelse instance.ctx, given) orelse return error.TypeError
    else
        std.math.nan(f64);
    if (std.math.isNan(milliseconds)) return set_value(instance, .empty);
    const allocator = instance.ctx.allocator;
    const text = if (input_type == .month) blk: {
        const at = dateOfTimeValue(milliseconds) orelse return set_value(instance, .empty);
        break :blk try std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}", .{ at.date.year, at.date.month });
    } else try numberToString(allocator, input_type, milliseconds);
    defer allocator.free(text);
    try set_value(instance, runtime.DOMString.initInterned(text));
}

/// Getter for willValidate: a candidate for constraint validation - not
/// barred: not hidden, reset or button; not disabled; not readonly where
/// readonly is specified; no datalist ancestor.
pub fn get_willValidate(instance: *runtime.Instance) anyerror!bool {
    return isCandidate(nodeOf(instance));
}

pub fn direct_willValidate(element: *const dom.NodeBase) bool {
    return isCandidate(element);
}

fn isCandidate(element: *const dom.NodeBase) bool {
    const given: forms.Given = .of(dom.element_data.ofElement(element));
    if (given.type) switch (typeIn(element)) {
        .hidden, .reset, .button => return false,
        else => {},
    };
    // HTML 4.10.5.3.3 bars validation when readonly is specified, even for
    // color/file/submit where readonly does not change mutability. Blink
    // ListedElement::RecalcWillValidate agrees; aligned stable cc74d2669f
    // form-validation-willValidate.html is C/F/S 73/73, 73/73, 73/73.
    if (given.disabled or given.readonly) return false;
    return !forms.validity.isBarredFromAround(element);
}

/// Getter for validity
pub fn get_validity(instance: *runtime.Instance) anyerror!*runtime.Instance {
    // HTML 4.10.21.3: the same live ValidityState on every access.
    const internal = try validationState(instance);
    if (forms.liveChild(internal.validity, internal.validity_generation)) |validity| return validity;
    const validity = try interfaces.ValidityState.init(instance.ctx.allocator, instance.ctx);
    errdefer runtime.Instance.deinit(validity);
    try @import("dom").custom_elements.setValidityControl(validity, instance);
    if (instance.ctx.hasEngine()) {
        try @import("engine").traceChildChecked(instance, validity, .{ .name = "validity" });
        internal.validity_traced = true;
    }
    internal.validity = validity;
    internal.validity_generation = runtime.SlabAllocator.generationOf(validity);
    return validity;
}

/// Getter for validationMessage
pub fn get_validationMessage(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initDupe(instance.ctx.allocator, direct_validationMessage(nodeOf(instance)));
}

/// HTML 4.10.21.3: "Return the empty string if this element is not a candidate for constraint validation or if this element satisfies its
/// constraints", else the words for what is wrong with it.
pub fn direct_validationMessage(element: *const dom.NodeBase) []const u8 {
    const found = problemsOf(element);
    return if (found.any() and isCandidate(element)) found.message(stateOf(element.instance()).restNow().validation.custom_error.asSlice()) else "";
}

/// The list of `labels` that has an instance, while it lives: a page's has none (codegen held_results.zig, "Kept objects").
pub inline fn kept_labels(state: *const State) ?*runtime.Instance {
    const internal = Own.ofState(state) orelse return null;
    return internal.restNow().labels.live();
}

/// Whether `labels` is null now, as it is in the Hidden state (codegen held_results.zig, `Kept.may_be_null`).
pub inline fn kept_none_labels(element: *const dom.NodeBase) bool {
    const data = dom.element_data.ofElement(element);
    return std.ascii.eqlIgnoreCase(data.valueAt(data.indexOfLocal("type") orelse return false).?, "hidden");
}

/// Getter for labels: null in the Hidden state, else the element's labels.
pub fn get_labels(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    if (typeOf(instance) == .hidden) return null;
    return try (try (getInternal(instance) orelse return error.InvalidStateError).restOf()).labels.get(instance);
}

/// Getter for capture
pub fn get_capture(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // HTML Media Capture 5: ordinary DOMString reflection, not limited to
    // known facing-mode values (HTML 2.6.1 getter steps 5-6).
    return reflection.get(runtime.DOMString, instance, .{ .name = "capture" });
}

/// File and Directory Entries API 5: "The webkitdirectory IDL attribute must
/// reflect the content attribute", which says that a file chooser picks a
/// directory (html file_selection.zig).
pub fn get_webkitdirectory(instance: *runtime.Instance) anyerror!bool {
    return reflection.get(bool, instance, .{ .name = "webkitdirectory" });
}

/// Getter for webkitEntries (File and Directory Entries API 5). Its text has null where the attribute does not apply; its type has no null, and
/// Chrome, Firefox and Safari give an empty array.
pub fn get_webkitEntries(instance: *runtime.Instance) anyerror!runtime.JSValue {
    const engine = @import("engine");
    const realm = instance.ctx;
    const files = (try get_files(instance)) orelse return (try engine.createFrozenArray(realm, &.{})).take();
    const entries = try @import("fs").entries.ofFiles(realm, files);
    defer realm.allocator.free(entries);
    const values = try realm.allocator.alloc(runtime.JSValue, entries.len);
    defer realm.allocator.free(values);
    for (entries, values) |entry, *value| value.* = .fromInstance(entry);
    return (try engine.createFrozenArray(realm, values)).take();
}

/// Setter for colorSpace
pub fn set_colorSpace(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("colorspace"), .{ .domstring = value });
}

/// Setter for files
pub fn set_files(instance: *runtime.Instance, value: ?*runtime.Instance) anyerror!void {
    // HTML 4.10.5.4 steps 1–2: ignore null/non-file; otherwise use this
    // exact FileList. Each input holding it supplies its own traced edge.
    if (typeOf(instance) != .file) return;
    const files = value orelse return;
    if (files.stateAs(interfaces.FileList.State) == null) return error.TypeError;
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    if (liveFiles(internal) == files) return;
    const rest = try internal.restOf();
    dropFiles(instance, internal);
    // The edge before the input names it (lane traceerr1).
    if (instance.ctx.hasEngine()) {
        try @import("engine").traceChildChecked(instance, files, .{ .name = "files" });
        rest.files_traced = true;
    }
    rest.selected_files = files;
    rest.selected_files_generation = runtime.SlabAllocator.generationOf(files);
    rest.selected_files_realm = files.ctx;
    dom.style.dynamicStateChanged(instance);
}

/// Setter for capture
pub fn set_capture(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    // HTML 2.6.1: set the content attribute; the generated accessor owns
    // the CEReactions scope around the common attribute-change algorithm.
    try reflection.set(runtime.DOMString, instance, .{ .name = "capture" }, value);
}

/// Setter for webkitdirectory: see its getter.
pub fn set_webkitdirectory(instance: *runtime.Instance, value: bool) anyerror!void {
    return reflection.set(bool, instance, .{ .name = "webkitdirectory" }, value);
}

/// Operation: showPicker
pub fn call_showPicker(instance: *runtime.Instance) anyerror!void {
    const input_type = typeOf(instance);
    // HTML showPicker steps 1–3: mutability, origin, then activation.
    if (!isMutable(instance, input_type)) return error.InvalidStateError;
    if (input_type != .file and input_type != .color) try forms.picker.requireSameOriginWithTop(instance);
    _ = try forms.picker.requireActivation(instance);
    // Step 4: also the file/color states' input activation behavior.
    showPickerIfApplicable(instance, input_type);
}

fn showPickerIfApplicable(instance: *runtime.Instance, input_type: InputType) void {
    const activation = @import("html").user_activation;
    const window = activation.windowOfRealm(instance.ctx) orelse return;
    // "Show the picker, if applicable", steps 1–3: return quietly from
    // activation behavior when inactive/immutable; otherwise consume.
    if (!activation.hasTransientActivation(window) or !isMutable(instance, input_type)) return;
    activation.consume(window);
    // Step 4: if a host intercepts file chooser dialogs (CDP
    // Page.setInterceptFileChooserDialog), tell it and suppress the native
    // picker; only queue cancel when the interceptor asked for it.
    if (input_type == .file) {
        if (dom.browser_state.browsingContextOf(window)) |bc| {
            var intercepted = false;
            var cancel = false;
            const multiple = interfaces.Element.call_hasAttribute(instance, runtime.DOMString.initInterned("multiple")) catch false;
            @import("html").navigation.file_chooser.opened(bc.navigables, &.{
                .tab = bc.getTop().id,
                .navigable = bc.id,
                .input = instance,
                .multiple = multiple,
                .intercepted = &intercepted,
                .cancel = &cancel,
            });
            if (intercepted) {
                if (cancel) form_associated.queueCancelEvent(instance, &pendingSelectTasks);
                return;
            }
        }
    }
    // Otherwise a file dialog the platform cannot show is dismissed without a
    // selection: unsupported, or emulated - the built-in platforms' files a
    // host names by path, with no picker UI (their showFilePicker answers
    // none chosen; html/file_selection.zig takes the host's files). Use the
    // existing kept-control element-task mechanism for cancel.
    // TODO(file picker UI): a `.native` picker calls platform.showFilePicker
    // and applies its answer through html.file_selection; no platform has
    // one yet. Other pickers need host operations the protocol lacks.
    if (input_type == .file and @import("platform").capabilities.file_picker != .native) {
        form_associated.queueCancelEvent(instance, &pendingSelectTasks);
    }
}

/// Operation: setCustomValidity
pub fn call_setCustomValidity(instance: *runtime.Instance, @"error": runtime.DOMString) anyerror!void {
    // HTML setCustomValidity steps 1–2: normalize newlines, then replace.
    try (try validationState(instance)).setCustomError(instance.ctx.allocator, @"error".asSlice());
    dom.style.dynamicStateChanged(instance);
}

/// Operation: checkValidity
pub fn call_checkValidity(instance: *runtime.Instance) anyerror!bool {
    const element = nodeOf(instance);
    const found = problemsOf(element);
    return !found.any() or try forms.checkValidity(instance, isCandidate(element), found.flags());
}

/// One with nothing wrong has no event to fire, and what is around it does not matter.
pub fn direct_checkValidity(element: *const dom.NodeBase) error{AskGeneric}!bool {
    return if (problemsOf(element).any() and isCandidate(element)) error.AskGeneric else true;
}

/// Operation: reportValidity
pub fn call_reportValidity(instance: *runtime.Instance) anyerror!bool {
    const element = nodeOf(instance);
    const found = problemsOf(element);
    return !found.any() or try forms.reportValidity(instance, isCandidate(element), found.flags());
}

// ============================================================================
// Text control selections (§ 4.10.20)
// ============================================================================

fn pendingSelectTasks(instance: *runtime.Instance) ?*u32 {
    const internal = getInternal(instance) orelse return null;
    return &(internal.restOf() catch return null).pending_select_tasks;
}

fn selectionchangeScheduled(instance: *runtime.Instance) ?*bool {
    const internal = getInternal(instance) orelse return null;
    return &(internal.restOf() catch return null).selectionchange_scheduled;
}

/// "Set the selection range": changes queue select and selectionchange, in the
/// order in which Chrome 160 and Firefox 162 fire them (no text orders the two).
fn setSelectionRange(instance: *runtime.Instance, start: ?u32, end: ?u32, direction: ?[]const u8) void {
    const internal = getInternal(instance) orelse return;
    @import("html").field_caret.selectedByScript(instance);
    const length = relevantValueLength(instance);
    if (internal.selection.setRange(start, end, direction, length)) {
        form_associated.queueSelectEvent(instance, &pendingSelectTasks);
        dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
    }
}

/// The text control selection of a control with editable text, also where
/// the selection APIs do not apply (dom.form_controls.editor_selection).
fn editorSelection(instance: *runtime.Instance) ?dom.form_controls.EditorSelection {
    const input_type = typeOf(instance);
    if (!input_type.selectionApplies() and input_type != .email and input_type != .number) return null;
    const selection = currentSelection(instance);
    return .{ .start = selection.start, .end = selection.end, .backward = selection.direction == .backward };
}

/// A user's caret movement (dom.form_controls.set_editor_selection): the
/// selection moves and selectionchange is scheduled, as for a user edit;
/// no select event (that is setSelectionRange's step 6).
fn setEditorSelection(instance: *runtime.Instance, selection: dom.form_controls.EditorSelection) void {
    const internal = getInternal(instance) orelse return;
    if (editorSelection(instance) == null) return;
    const length = relevantValueLength(instance);
    const start = @min(selection.start, length);
    const end = @min(@max(selection.end, start), length);
    const next: form_associated.TextSelection = .{ .start = start, .end = end, .direction = if (start == end) .none else if (selection.backward) .backward else .forward };
    const previous = currentSelection(instance);
    internal.selection = next;
    if (!std.meta.eql(previous, next)) dom.selection.scheduleTextControlSelectionchange(instance, &selectionchangeScheduled) catch {};
}

/// The selection as it reads now.
fn currentSelection(instance: *runtime.Instance) form_associated.TextSelection {
    const internal = madeState(instance) orelse return .{};
    return internal.selection.clamped(relevantValueLength(instance));
}

/// `currentSelection` for a direct member (codegen direct_members.zig): of a control whose text it can read in place (`direct_value`) and
/// whose type has a selection.
fn selectionOf(element: *const dom.NodeBase) error{AskGeneric}!form_associated.TextSelection {
    const input_type = typeIn(element);
    if (!input_type.selectionApplies()) return error.AskGeneric;
    const internal = stateOf(element.instance());
    const text = internal.restNow().editor_text orelse try keptText(element, input_type, if (input_type.valueMode() == .value) internal.value else null);
    return internal.selection.clamped(form_associated.utf16Length(text));
}

pub fn direct_selectionStart(element: *const dom.NodeBase) error{AskGeneric}!u32 {
    return (try selectionOf(element)).start;
}

pub fn direct_selectionEnd(element: *const dom.NodeBase) error{AskGeneric}!u32 {
    return (try selectionOf(element)).end;
}

/// Getter for selectionStart: null where it does not apply.
pub fn get_selectionStart(instance: *runtime.Instance) anyerror!?u32 {
    if (!typeOf(instance).selectionApplies()) return null;
    return currentSelection(instance).start;
}

/// Getter for selectionEnd: null where it does not apply.
pub fn get_selectionEnd(instance: *runtime.Instance) anyerror!?u32 {
    if (!typeOf(instance).selectionApplies()) return null;
    return currentSelection(instance).end;
}

/// Getter for selectionDirection: null where it does not apply.
pub fn get_selectionDirection(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    if (!typeOf(instance).selectionApplies()) return null;
    return runtime.DOMString.initInterned(currentSelection(instance).direction.keyword());
}

fn noSelection(instance: *runtime.Instance) error{InvalidStateError} {
    return runtime.exception_text.failWith(error.InvalidStateError, "An input element of the type '{s}' has no selection.", .{typeOf(instance).keyword()});
}

/// Setter for selectionStart: "1. ... throw InvalidStateError where it does
/// not apply. 2. Let end be the value of this element's selectionEnd
/// attribute. 3. If end is less than the given value, set end to the given
/// value. 4. Set the selection range with the given value, end, and the
/// value of this element's selectionDirection attribute." A null start is 0.
pub fn set_selectionStart(instance: *runtime.Instance, value: ?u32) anyerror!void {
    if (!typeOf(instance).selectionApplies()) return noSelection(instance);
    const current = currentSelection(instance);
    const start = value orelse 0;
    const end = @max(current.end, start);
    setSelectionRange(instance, start, end, current.direction.keyword());
}

/// Setter for selectionEnd: "Set the selection range with the value of this
/// element's selectionStart attribute, the given value, and the value of
/// this element's selectionDirection attribute."
pub fn set_selectionEnd(instance: *runtime.Instance, value: ?u32) anyerror!void {
    if (!typeOf(instance).selectionApplies()) return noSelection(instance);
    const current = currentSelection(instance);
    setSelectionRange(instance, current.start, value, current.direction.keyword());
}

/// Setter for selectionDirection: "Set the selection range with the value of
/// this element's selectionStart attribute, the value of this element's
/// selectionEnd attribute, and the given value."
pub fn set_selectionDirection(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (!typeOf(instance).selectionApplies()) return noSelection(instance);
    const current = currentSelection(instance);
    setSelectionRange(instance, current.start, current.end, if (value) |v| v.asSlice() else null);
}

/// Operation: select - "1. If this element is an input element, and either
/// select() does not apply to this element or the corresponding control has
/// no selectable text, return. 2. Set the selection range with 0 and
/// infinity." It gives the element the focus before that, and scrolls nothing (docs/deviations.md; GitHub #2590).
pub fn call_select(instance: *runtime.Instance) anyerror!void {
    const input_type = typeOf(instance);
    if (!input_type.selectApplies()) return;
    // Only the text-entry states have text to select here: the others are
    // pickers with no text of their own.
    if (!input_type.selectionApplies() and input_type != .email and input_type != .number) return;
    @import("html").focus.focusMethod(instance, null, true);
    setSelectionRange(instance, 0, std.math.maxInt(u32), null);
}

/// Operation: setSelectionRange
pub fn call_setSelectionRange(instance: *runtime.Instance, start: u32, end: u32, direction: webidl.Opt(runtime.DOMString)) anyerror!void {
    if (!typeOf(instance).selectionApplies()) return noSelection(instance);
    setSelectionRange(instance, start, end, if (direction.was_passed) direction.value.asSlice() else null);
}

/// setRangeText() steps 1-14 for both overloads.
fn setRangeText(instance: *runtime.Instance, replacement: []const u8, range: ?[2]u32, mode: ?form_associated.SelectionMode) !void {
    // 1. Where it does not apply: InvalidStateError.
    if (!typeOf(instance).selectionApplies()) return noSelection(instance);
    const internal = getInternal(instance) orelse return error.InvalidStateError;
    const current = try currentValue(instance);
    defer internal.allocator.free(current);
    // 3-13.
    const result = try form_associated.setRangeText(internal.allocator, current, currentSelection(instance), replacement, range, mode);
    defer internal.allocator.free(result.value);
    // 2. Set the dirty value flag; 9-10 the relevant value changed.
    try internal.setValue(result.value);
    dom.style.dynamicStateChanged(instance);
    dom.style.engine.resource_loading.font_loading.controlValueChanged(instance, internal.has_style_state);
    if (dom.inspector_probes.active()) dom.inspector_probes.controlValueChanged(instance);
    // 14. Set the selection range with selection start and selection end.
    setSelectionRange(instance, result.selection_start, result.selection_end, null);
}

/// Operation: setRangeText(replacement)
pub fn call_setRangeText(instance: *runtime.Instance, replacement: runtime.DOMString) anyerror!void {
    try setRangeText(instance, replacement.asSlice(), null, null);
}

/// Operation: setRangeText(replacement, start, end, selectionMode)
pub fn call_setRangeText__1(instance: *runtime.Instance, replacement: runtime.DOMString, start: u32, end: u32, selectionMode: webidl.Opt(enums.SelectionMode)) anyerror!void {
    try setRangeText(instance, replacement.asSlice(), .{ start, end }, selectionModeOf(selectionMode));
}

/// The SelectionMode argument of setRangeText(replacement, start, end,
/// selectionMode): "preserve" when not given.
fn selectionModeOf(mode: webidl.Opt(enums.SelectionMode)) form_associated.SelectionMode {
    if (!mode.was_passed) return .preserve;
    return switch (mode.value) {
        ._select_ => .select,
        ._start_ => .start,
        ._end_ => .end,
        ._preserve_ => .preserve,
    };
}
