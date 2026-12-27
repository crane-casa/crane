//! Reflecting content attributes in IDL attributes (HTML 2.6.1), for an
//! element reflected target.
//!
//! Every [Reflect], [ReflectSetter], [ReflectURL], [ReflectNonNegative],
//! [ReflectPositive] and [ReflectPositiveWithFallback] attribute's generated
//! getter and setter end here when the impl does not implement them itself
//! (`src/webidl/codegen/reflect.zig` writes the call):
//!
//!     return try reflection.get(u32, instance, .{ .name = "colspan", .default = 1, .range = .{ 1, 1000 } });
//!
//! The IDL type picks the algorithm; `Spec` carries the reflected content
//! attribute name and the [ReflectURL], [ReflectNonNegative],
//! [ReflectPositive], [ReflectPositiveWithFallback], [ReflectDefault] and
//! [ReflectRange] modifiers.
//!
//! Reads use ElementData; writes use the DOM attribute algorithms, which
//! run attribute change steps and queue mutations and custom element
//! reactions. The generated accessor owns the CEReactions scope.
//! "Get the content attribute" matches namespace and local name, with a
//! null namespace, never a qualified name that could name an attribute in
//! another namespace. Setting and deleting use that same null namespace.
//!
//! Not here: an ElementInternals reflected target (its element's internal
//! content attribute map - codegen reflects nothing on it), `Element?` and
//! `FrozenArray<Element>?` (they hold explicitly set attr-elements).
//! Enumerated members call `getEnumerated` with their canonical keywords
//! and defaults; the current generated [Reflect*] defaults are not enums.

const std = @import("std");
const infra = @import("infra");
const invariant = @import("invariant");
const hot = invariant.hot;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const attribute_names = @import("attribute_names.zig");
const attribute_values = @import("attribute_values.zig");
const element_data = @import("element_data.zig");
const element_attributes = @import("element_attributes.zig");
const CallText = @import("call_text.zig").CallText;
const NameId = attribute_names.NameId;
const NodeBase = @import("node_base.zig").NodeBase;
const encoding_parse = @import("encoding_parse.zig");
const plain_urls = @import("plain_urls.zig");
const token_lists = @import("token_lists.zig");

const DOMString = runtime.DOMString;
const USVString = runtime.USVString;

/// Which "limited to only ..." a numeric reflection is.
pub const Limit = enum {
    none,
    /// [ReflectNonNegative] (long): "limited to only non-negative numbers".
    non_negative,
    /// [ReflectPositive] (unsigned long, double): "limited to only positive
    /// numbers".
    positive,
    /// [ReflectPositiveWithFallback] (unsigned long): "limited to only
    /// positive numbers with fallback".
    positive_with_fallback,
};

/// One reflected attribute, as the generated code states it.
pub const Spec = struct {
    /// The reflected content attribute name.
    name: []const u8,
    /// [ReflectURL]: "treated as a URL".
    url: bool = false,
    limit: Limit = .none,
    /// [ReflectDefault]. An f64 holds every integer default (long, unsigned
    /// long) exactly, and the decimal a double one takes.
    default: ?f64 = null,
    /// [ReflectRange] (unsigned long): "clamped to the range [min, max]".
    range: ?[2]u32 = null,
};

/// The canonical keywords and getter results for a limited-to-known-values
/// attribute. Defaults describe the resulting state: "" for a nonnullable
/// attribute with no keyword, null for a nullable attribute with no keyword.
pub const EnumeratedSpec = struct {
    name: []const u8,
    keywords: []const []const u8,
    missing: ?[]const u8 = "",
    invalid: ?[]const u8 = "",
};

/// Referrer Policy section 3, including the empty-string policy.
pub const referrer_policy_keywords: []const []const u8 = &.{
    "",
    "no-referrer",
    "no-referrer-when-downgrade",
    "same-origin",
    "origin",
    "strict-origin",
    "origin-when-cross-origin",
    "strict-origin-when-cross-origin",
    "unsafe-url",
};

/// HTML 2.6.1 DOMString/DOMString? getter steps 1-4: resolve the enumerated
/// state, then return its canonical keyword. These bytes are comptime
/// constants, so the returned DOMString does not borrow attribute storage.
pub fn getEnumerated(comptime T: type, instance: *runtime.Instance, comptime spec: EnumeratedSpec) !T {
    if (T != DOMString and T != ?DOMString) @compileError("An enumerated reflector returns DOMString or DOMString?");
    if (T == DOMString and (spec.missing == null or spec.invalid == null)) @compileError("A nonnullable enumerated reflector needs string defaults");
    const attribute = try getContentAttribute(instance, spec.name);
    const keyword = keywordOf(if (attribute) |value| value.asSlice() else null, spec);
    if (T == ?DOMString) return if (keyword) |text| DOMString.initInterned(text) else null;
    return DOMString.initInterned(keyword.?);
}

/// The canonical keyword of the state `content`, the attribute's value or null, selects.
fn keywordOf(content: ?[]const u8, comptime spec: EnumeratedSpec) ?[]const u8 {
    const value = content orelse return spec.missing;
    // HTML 2.3.2: keywords match ASCII case-insensitively, without
    // trimming whitespace. An unknown keyword selects the invalid state.
    for (spec.keywords) |known| {
        if (std.ascii.eqlIgnoreCase(value, known)) return known;
    }
    return spec.invalid;
}

/// `getEnumerated` as a function of the element alone: the direct member of an attribute limited to known values, as `Direct` is
/// of a reflected one. Never null.
pub fn DirectEnumerated(comptime spec: EnumeratedSpec) type {
    return struct {
        pub fn read(element: *const NodeBase) []const u8 {
            const data = element_data.ofElement(element);
            const index = data.indexOfLocal(spec.name) orelse return comptime spec.missing.?;
            return keywordOf(data.valueAt(index).?, spec).?;
        }
    };
}

/// The getter steps of a reflected IDL attribute of Zig type `T`.
///
/// A string result is the caller's: script's binding frees it, and a Zig
/// caller must (docs/lessons/architecture-interface-getters-clone-and-hand-you-the-memory.md).
pub fn get(comptime T: type, instance: *runtime.Instance, comptime spec: Spec) !T {
    return switch (T) {
        DOMString => getString(instance, spec),
        ?DOMString => getNullableString(instance, spec),
        USVString => getUSVString(instance, spec),
        bool => getBoolean(instance, spec),
        i32 => getLong(instance, spec),
        u32 => getUnsignedLong(instance, spec),
        f64 => getDouble(instance, spec),
        *runtime.Instance => getTokenList(instance, spec),
        else => @compileError("HTML 2.6.1 reflection of Zig type " ++ @typeName(T) ++ " is not implemented"),
    };
}

/// The setter steps of a reflected IDL attribute of Zig type `T`.
pub fn set(comptime T: type, instance: *runtime.Instance, comptime spec: Spec, value: T) !void {
    return switch (T) {
        DOMString => setContentAttribute(instance, spec.name, value.asSlice()),
        ?DOMString => setNullableString(instance, spec, value),
        USVString => setContentAttribute(instance, spec.name, value),
        bool => setBoolean(instance, spec, value),
        i32 => setLong(instance, spec, value),
        u32 => setUnsignedLong(instance, spec, value),
        f64 => setDouble(instance, spec, value),
        else => @compileError("HTML 2.6.1 reflection of Zig type " ++ @typeName(T) ++ " is not implemented"),
    };
}

/// The getter steps of a reflected IDL attribute of Zig type `T` as a function of the element alone: the attribute's direct
/// member, which the binding answers script with (codegen direct_members.zig `reflects`; lane bind621, GitHub #621). It copies
/// nothing, and it is the steps `get` runs. A URL's answers where the attribute is written as its url is serialized, a USVString's
/// where the text has nothing to convert; the getter parses and converts the rest.
///
/// The three browsers read them so: Blink's generated getter calls `FastGetAttribute`, `FastHasAttribute` or
/// `GetIntegralAttribute` with a static name (bind_gen/interface.py _make_reflect_accessor_func_name), WebKit's
/// `attributeWithoutSynchronization(HTMLNames::titleAttr)` (CodeGeneratorJS.pm), Gecko's `GetHTMLAttr(nsGkAtoms::title, ...)`
/// (nsGenericHTMLElement.h).
pub fn Direct(comptime T: type, comptime spec: Spec) type {
    return struct {
        pub const read = switch (T) {
            DOMString => if (spec.url) url else string,
            ?DOMString => nullableString,
            bool => boolean,
            i32 => long,
            u32 => unsignedLong,
            USVString => if (spec.url) url else scalarValues,
            else => @compileError("a reflected " ++ @typeName(T) ++ " has no direct member"),
        };

        /// "Get the content attribute" (`getContentAttribute`).
        fn content(element: *const NodeBase) callconv(hot) ?[]const u8 {
            const data = element_data.ofElement(element);
            return data.valueAt(data.indexOfLocal(spec.name) orelse return null).?;
        }

        fn string(element: *const NodeBase) []const u8 {
            // Steps 5-6.
            return content(element) orelse "";
        }

        fn nullableString(element: *const NodeBase) ?[]const u8 {
            return content(element);
        }

        /// A USVString's steps 5-6: a text that can have a lone surrogate - WTF-8 begins one with 0xED - is the getter's to convert.
        fn scalarValues(element: *const NodeBase) error{AskGeneric}![]const u8 {
            const text = string(element);
            return if (std.mem.indexOfScalar(u8, text, 0xED) != null) error.AskGeneric else text;
        }

        /// A URL's steps 3.1-3.3, for one that is written as its result is (dom.plain_urls): what the parser and the serializer
        /// would make of it is in the attribute and the document's base URL already. Any other is the getter's to parse.
        fn url(element: *const NodeBase) error{AskGeneric}!plain_urls.JoinedText {
            return resolved(element, content(element) orelse return .{});
        }

        fn boolean(element: *const NodeBase) bool {
            return element_data.ofElement(element).indexOfLocal(spec.name) != null;
        }

        fn long(element: *const NodeBase) i32 {
            return longOf(content(element), spec);
        }

        fn unsignedLong(element: *const NodeBase) u32 {
            return unsignedLongOf(content(element), spec);
        }
    };
}

/// `reference` against the base URL of `element`'s node document, serialized, where it is written as that is.
pub fn resolved(element: *const NodeBase, reference: []const u8) error{AskGeneric}!plain_urls.JoinedText {
    const document = element.documentBase() orelse return error.AskGeneric;
    const base = @import("document_internals.zig").documentBaseURL(document.instance()) orelse return error.AskGeneric;
    const url = plain_urls.resolve(base, reference) orelse return error.AskGeneric;
    if (comptime @import("builtin").mode == .debug) checkResolved(element.instance(), reference, url);
    return url;
}

/// Debug: `url` is what the parser and the serializer make of `reference`.
fn checkResolved(element: *runtime.Instance, reference: []const u8, url: plain_urls.JoinedText) void {
    const made = (encodingParseAndSerialize(element, reference) catch return) orelse invariant.fail(@src(), "a URL was read off a reference that the parser fails");
    defer element.ctx.allocator.free(made);
    invariant.assert(made.len == url.len() and std.mem.startsWith(u8, made, url.first) and std.mem.endsWith(u8, made, url.second), @src());
}

// ---------------------------------------------------------------------------
// The setters as direct members
// ---------------------------------------------------------------------------

/// `set` of a reflected IDL attribute as a direct member (codegen's direct_members.zig; lane ins653, GitHub #856): a function of
/// the element and the value alone, for a change of the content attribute that nobody is told of
/// (element_attributes.setDirectly, which asks). `void` where there is none: the impl has a setter of its own (`own`), the IDL
/// type is another one, or the content attribute has no static name.
pub fn directSetter(comptime T: type, comptime spec: Spec, comptime own: bool) DirectSetter(T, spec, own) {
    if (comptime DirectSetter(T, spec, own) == void) return;
    const name = comptime attribute_names.comptimeLocalId(spec.name);
    return switch (T) {
        DOMString, ?DOMString, USVString => struct {
            fn set(element: *NodeBase, value: *CallText) error{AskGeneric}!void {
                // A USVString with a lone surrogate has another character in its place.
                if (T == USVString and !value.isAscii()) return error.AskGeneric;
                return element_attributes.setDirectly(element, name, value);
            }
        }.set,
        bool => struct {
            fn set(element: *NodeBase, value: bool) error{AskGeneric}!void {
                return setBooleanDirectly(element, name, value);
            }
        }.set,
        i32 => struct {
            fn set(element: *NodeBase, value: i32) error{AskGeneric}!void {
                return setIntegerDirectly(element, name, longToSet(spec, value) catch return error.AskGeneric);
            }
        }.set,
        u32 => struct {
            fn set(element: *NodeBase, value: u32) error{AskGeneric}!void {
                return setIntegerDirectly(element, name, unsignedLongToSet(spec, value) catch return error.AskGeneric);
            }
        }.set,
        else => @compileError("no direct setter of " ++ @typeName(T)),
    };
}

fn DirectSetter(comptime T: type, comptime spec: Spec, comptime own: bool) type {
    if (own or attribute_names.staticLocalId(spec.name) == null) return void;
    return switch (T) {
        DOMString, ?DOMString, USVString => fn (*NodeBase, *CallText) error{AskGeneric}!void,
        bool => fn (*NodeBase, bool) error{AskGeneric}!void,
        i32 => fn (*NodeBase, i32) error{AskGeneric}!void,
        u32 => fn (*NodeBase, u32) error{AskGeneric}!void,
        else => void,
    };
}

/// The boolean setter steps, for a direct member.
pub fn setBooleanDirectly(element: *NodeBase, name: NameId, value: bool) error{AskGeneric}!void {
    return if (value) element_attributes.setValueDirectly(element, name, .empty) else element_attributes.removeDirectly(element, name);
}

/// The content attribute `name` set to the shortest integer that is `value`.
fn setIntegerDirectly(element: *NodeBase, name: NameId, value: i64) error{AskGeneric}!void {
    var buffer: [16]u8 = undefined;
    const digits = std.fmt.bufPrint(&buffer, "{d}", .{value}) catch |err| invariant.unexpected(err, @src());
    const scope = element_data.ofElement(element).scope;
    const number = attribute_values.intern(scope, digits) catch return error.AskGeneric;
    element_attributes.setValueDirectly(element, name, number) catch {
        attribute_values.release(scope, number);
        return error.AskGeneric;
    };
}

// ---------------------------------------------------------------------------
// The element reflected target's four algorithms
// ---------------------------------------------------------------------------

/// "Get the content attribute": the value of the attribute whose namespace is
/// null and local name is `name`, or null. Borrows the attribute's bytes;
/// string getters copy them for their caller before returning.
fn getContentAttribute(instance: *runtime.Instance, comptime name: []const u8) !?DOMString {
    const data = element_data.of(instance) orelse return error.InvalidStateError;
    const attribute = element_data.getAttributeByNamespaceAndLocalName(data, null, name) orelse return null;
    return DOMString.initInterned(attribute.value);
}

/// "Set the content attribute" with `value`: set an attribute value given
/// the element, `name` and `value`. The DOM copies `value`.
fn setContentAttribute(instance: *runtime.Instance, comptime name: []const u8, value: []const u8) !void {
    try element_attributes.set(instance, name, value, .{});
}

/// "Delete the content attribute".
fn deleteContentAttribute(instance: *runtime.Instance, comptime name: []const u8) !void {
    element_attributes.remove(instance, null, name);
}

// ---------------------------------------------------------------------------
// DOMString, DOMString?, USVString
// ---------------------------------------------------------------------------

/// DOMString getter for a generated [Reflect*] default. Enumerated members
/// use getEnumerated for steps 3-4.
fn getString(instance: *runtime.Instance, comptime spec: Spec) !DOMString {
    const allocator = instance.ctx.allocator;
    // [ReflectURL] on a DOMString (HTMLObjectElement.codeBase, which the IDL
    // declares so): the URL steps, as a DOMString.
    if (spec.url) {
        const url = try urlString(instance, spec);
        // Allocated for the caller unless empty, so it is the DOMString's own.
        return if (url.len == 0) DOMString.initEmpty() else DOMString.initOwned(@constCast(url));
    }
    // Step 2.
    var value = try getContentAttribute(instance, spec.name) orelse {
        // Step 5: "If contentAttributeValue is null, then return the empty
        // string."
        return DOMString.initEmpty();
    };
    defer value.deinit(allocator);
    // Step 6: a copy the caller owns.
    return DOMString.initDupe(allocator, value.asSlice());
}

/// DOMString? getter: the value, or null. No [Reflect*] DOMString? attribute
/// is enumerated (step 4).
fn getNullableString(instance: *runtime.Instance, comptime spec: Spec) !?DOMString {
    var value = try getContentAttribute(instance, spec.name) orelse return null;
    defer value.deinit(instance.ctx.allocator);
    return try DOMString.initDupe(instance.ctx.allocator, value.asSlice());
}

/// DOMString? setter.
fn setNullableString(instance: *runtime.Instance, comptime spec: Spec, value: ?DOMString) !void {
    // Step 1: "If the given value is null, then run this's delete the content
    // attribute."
    const given = value orelse return deleteContentAttribute(instance, spec.name);
    // Step 2: "Otherwise, run this's set the content attribute with the given
    // value."
    try setContentAttribute(instance, spec.name, given.asSlice());
}

/// USVString getter, optionally treated as a URL. Owned by
/// `instance.ctx.allocator` unless empty.
fn getUSVString(instance: *runtime.Instance, comptime spec: Spec) !USVString {
    if (spec.url) return urlString(instance, spec);
    // Step 2.
    var value = try getContentAttribute(instance, spec.name) orelse {
        // A null here reaches step 4 with nothing to convert: the steps have
        // no null check outside the URL case (3.1), and every engine returns
        // the empty string, as the non-nullable type requires.
        return "";
    };
    defer value.deinit(instance.ctx.allocator);
    // Step 4: "Return contentAttributeValue, converted to a scalar value
    // string."
    return scalarValueString(instance.ctx.allocator, value.asSlice());
}

/// The "treated as a URL" steps (USVString getter step 3, then step 4),
/// owned by `instance.ctx.allocator` unless empty.
fn urlString(instance: *runtime.Instance, comptime spec: Spec) ![]const u8 {
    // Steps 1-2.
    var value = try getContentAttribute(instance, spec.name) orelse {
        // Step 3.1: "If contentAttributeValue is null, then return the empty
        // string."
        return "";
    };
    defer value.deinit(instance.ctx.allocator);
    // Steps 3.2-3.3: "Let urlString be the result of
    // encoding-parsing-and-serializing a URL given contentAttributeValue,
    // relative to element's node document. If urlString is not failure, then
    // return urlString."
    if (try encodingParseAndSerialize(instance, value.asSlice())) |url| return url;
    // Step 4.
    return scalarValueString(instance.ctx.allocator, value.asSlice());
}

/// HTML "encoding-parsing-and-serializing a URL" given `input`, relative to
/// `element`'s node document - encoding_parse, with the document's base
/// URL and character encoding - or null for failure. Owned by
/// `element.ctx.allocator`.
fn encodingParseAndSerialize(element: *runtime.Instance, input: []const u8) !?[]const u8 {
    return encoding_parse.encodingParseAndSerialize(element, input);
}

/// Infra "convert to a scalar value string": every lone surrogate - WTF-8 in
/// Crane's strings - becomes U+FFFD. Owned by `allocator` unless empty.
fn scalarValueString(allocator: std.mem.Allocator, value: []const u8) ![]const u8 {
    if (value.len == 0) return "";
    return std.unicode.wtf8ToUtf8LossyAlloc(allocator, value) catch |err| switch (err) {
        error.OutOfMemory => return err,
        // Not WTF-8 at all: the replacement is per byte sequence; copying it
        // unchanged is the least surprising of the wrong answers.
        error.InvalidWtf8 => try allocator.dupe(u8, value),
    };
}

// ---------------------------------------------------------------------------
// boolean
// ---------------------------------------------------------------------------

/// boolean getter: "If contentAttributeValue is null, then return false.
/// Return true." Presence is all that counts - `disabled="false"` is true.
fn getBoolean(instance: *runtime.Instance, comptime spec: Spec) !bool {
    return (try getContentAttribute(instance, spec.name)) != null;
}

/// boolean setter.
fn setBoolean(instance: *runtime.Instance, comptime spec: Spec, value: bool) !void {
    // Step 1: false deletes the content attribute; step 2: true sets it to
    // the empty string.
    if (value) {
        try setContentAttribute(instance, spec.name, "");
    } else {
        try deleteContentAttribute(instance, spec.name);
    }
}

// ---------------------------------------------------------------------------
// long
// ---------------------------------------------------------------------------

/// long getter, optionally limited to only non-negative numbers, optionally
/// with a default value.
fn getLong(instance: *runtime.Instance, comptime spec: Spec) !i32 {
    // Step 1.
    var content = try getContentAttribute(instance, spec.name);
    defer if (content) |*c| c.deinit(instance.ctx.allocator);
    return longOf(if (content) |value| value.asSlice() else null, spec);
}

/// The long getter's steps from the second, given contentAttributeValue.
fn longOf(content: ?[]const u8, comptime spec: Spec) i32 {
    comptime std.debug.assert(spec.limit == .none or spec.limit == .non_negative);
    // Step 2.
    if (content) |value| {
        // Step 2.1.
        const parsed = if (spec.limit == .non_negative)
            parseNonNegativeInteger(value)
        else
            parseInteger(value);
        // Step 2.2: "If parsedValue is not an error and is within the long
        // range, then return parsedValue."
        if (parsed) |n| {
            if (n >= std.math.minInt(i32) and n <= std.math.maxInt(i32)) return @intCast(n);
        }
    }
    // Step 3.
    if (spec.default) |d| return @intFromFloat(d);
    // Step 4.
    if (spec.limit == .non_negative) return -1;
    // Step 5.
    return 0;
}

/// long setter.
fn setLong(instance: *runtime.Instance, comptime spec: Spec, value: i32) !void {
    const integer = try longToSet(spec, value);
    // Step 2: the shortest valid integer - `{d}` is exactly that.
    var buffer: [16]u8 = undefined;
    try setContentAttribute(instance, spec.name, std.fmt.bufPrint(&buffer, "{d}", .{integer}) catch |err| invariant.unexpected(err, @src()));
}

/// The integer that the long setter steps set the content attribute to.
inline fn longToSet(comptime spec: Spec, value: i32) error{IndexSizeError}!i32 {
    // Step 1: "If the reflected IDL attribute is limited to only non-negative
    // numbers and the given value is negative, then throw an
    // "IndexSizeError" DOMException."
    if (spec.limit == .non_negative and value < 0) return error.IndexSizeError;
    return value;
}

// ---------------------------------------------------------------------------
// unsigned long
// ---------------------------------------------------------------------------

/// The largest value an unsigned long reflection returns or writes: the long
/// range's, so a value survives a round trip through a signed attribute.
const max_unsigned_long_reflected: u32 = 2147483647;

/// The minimum of the unsigned long getter steps 2-4 and setter steps 2-3.
fn unsignedMinimum(comptime spec: Spec, comptime clamped: bool) u32 {
    var minimum: u32 = 0;
    if (spec.limit == .positive or spec.limit == .positive_with_fallback) minimum = 1;
    if (clamped) if (spec.range) |range| {
        minimum = range[0];
    };
    return minimum;
}

/// unsigned long getter, optionally limited to only positive numbers (with
/// or without fallback) or clamped to a range, optionally with a default.
fn getUnsignedLong(instance: *runtime.Instance, comptime spec: Spec) !u32 {
    // Step 1.
    var content = try getContentAttribute(instance, spec.name);
    defer if (content) |*c| c.deinit(instance.ctx.allocator);
    return unsignedLongOf(if (content) |value| value.asSlice() else null, spec);
}

/// The unsigned long getter's steps from the second, given
/// contentAttributeValue.
fn unsignedLongOf(content: ?[]const u8, comptime spec: Spec) u32 {
    comptime std.debug.assert(spec.limit != .non_negative);
    // Steps 2-4.
    const minimum = comptime unsignedMinimum(spec, true);
    // Step 5.
    const maximum: u32 = if (spec.range) |range| range[1] else max_unsigned_long_reflected;
    // Step 6.
    if (content) |value| {
        // Step 6.1.
        if (parseNonNegativeInteger(value)) |n| {
            // Step 6.2: in range.
            if (n >= minimum and n <= maximum) return @intCast(n);
            // Step 6.3: clamped.
            if (spec.range != null) {
                if (n < minimum) return minimum;
                return maximum;
            }
        }
    }
    // Step 7.
    if (spec.default) |d| return @intFromFloat(d);
    // Step 8.
    return minimum;
}

/// unsigned long setter.
fn setUnsignedLong(instance: *runtime.Instance, comptime spec: Spec, value: u32) !void {
    const integer = try unsignedLongToSet(spec, value);
    // Step 7: the shortest valid non-negative integer.
    var buffer: [16]u8 = undefined;
    try setContentAttribute(instance, spec.name, std.fmt.bufPrint(&buffer, "{d}", .{integer}) catch |err| invariant.unexpected(err, @src()));
}

/// The integer that the unsigned long setter steps set the content attribute
/// to. "Clamped to the range has no effect on the setter steps."
inline fn unsignedLongToSet(comptime spec: Spec, value: u32) error{IndexSizeError}!u32 {
    // Step 1: "If the reflected IDL attribute is limited to only positive
    // numbers and the given value is 0, then throw an "IndexSizeError"
    // DOMException."
    if (spec.limit == .positive and value == 0) return error.IndexSizeError;
    // Steps 2-3.
    const minimum = comptime unsignedMinimum(spec, false);
    // Step 4.
    var new_value: u32 = minimum;
    // Step 5.
    if (spec.default) |d| new_value = @intFromFloat(d);
    // Step 6.
    if (value >= minimum and value <= max_unsigned_long_reflected) new_value = value;
    return new_value;
}

// ---------------------------------------------------------------------------
// double
// ---------------------------------------------------------------------------

/// double getter, optionally limited to only positive numbers, optionally
/// with a default.
fn getDouble(instance: *runtime.Instance, comptime spec: Spec) !f64 {
    comptime std.debug.assert(spec.limit == .none or spec.limit == .positive);
    // Step 1.
    var content = try getContentAttribute(instance, spec.name);
    defer if (content) |*c| c.deinit(instance.ctx.allocator);
    // Step 2.
    if (content) |value| {
        // Step 2.1.
        if (parseFloatingPoint(value.asSlice())) |parsed| {
            // Step 2.2.
            if (parsed > 0) return parsed;
            // Step 2.3.
            if (spec.limit != .positive) return parsed;
        }
    }
    // Step 3.
    if (spec.default) |d| return d;
    // Step 4.
    return 0;
}

/// double setter. Infinity and NaN never arrive: WebIDL's `double`
/// conversion throws a TypeError for them first.
fn setDouble(instance: *runtime.Instance, comptime spec: Spec, value: f64) !void {
    // Step 1: "If the reflected IDL attribute is limited to only positive
    // numbers and the given value is not greater than 0, then return."
    if (spec.limit == .positive and !(value > 0)) return;
    // Step 2: "the best representation of the number as a floating-point
    // number".
    var buffer: [32]u8 = undefined;
    try setContentAttribute(instance, spec.name, numberToString(&buffer, value));
}

// ---------------------------------------------------------------------------
// DOMTokenList
// ---------------------------------------------------------------------------

/// DOMTokenList getter: "a DOMTokenList object whose associated element is
/// this and associated attribute's local name is the reflected content
/// attribute name". Its setter is [PutForwards=value], which the generated
/// interface writes, so there is none here.
///
/// A new list per call: every such attribute is [SameObject], and the
/// generated getter caches the first one it is handed.
fn getTokenList(instance: *runtime.Instance, comptime spec: Spec) !*runtime.Instance {
    const list = try interfaces.DOMTokenList.init(instance.ctx.allocator, instance.ctx);
    errdefer interfaces.DOMTokenList.deinit(list);
    // DOMTokenList.init installed the association this needs.
    try token_lists.associate(list, instance, spec.name);
    return list;
}

// ---------------------------------------------------------------------------
// HTML 2.3.4 Numbers
// ---------------------------------------------------------------------------

/// Infra's ASCII whitespace: TAB, LF, FF, CR and SPACE. Not
/// `std.ascii.isWhitespace`, which also takes VT - and "\u000B7" is an
/// error to the rules below, not 7.
fn isAsciiWhitespace(c: u8) bool {
    return c == '\t' or c == '\n' or c == 0x0C or c == '\r' or c == ' ';
}

/// HTML 2.3.4.1 "rules for parsing integers"; null is an error. The value
/// saturates at the i64 range, which is far outside every range a caller
/// checks it against, so a saturated value is out of range exactly when the
/// true one is.
pub fn parseInteger(input: []const u8) ?i64 {
    // Step 2.
    var position: usize = 0;
    // Step 3.
    var negative = false;
    // Step 4: skip ASCII whitespace.
    while (position < input.len and isAsciiWhitespace(input[position])) position += 1;
    // Step 5.
    if (position >= input.len) return null;
    // Step 6.
    if (input[position] == '-') {
        negative = true;
        position += 1;
        if (position >= input.len) return null;
    } else if (input[position] == '+') {
        position += 1;
        if (position >= input.len) return null;
    }
    // Step 7.
    if (!std.ascii.isDigit(input[position])) return null;
    // Step 8: collect ASCII digits, as a base-ten integer.
    var value: i64 = 0;
    while (position < input.len and std.ascii.isDigit(input[position])) : (position += 1) {
        value = value *| 10 +| @as(i64, input[position] - '0');
    }
    // Step 9.
    return if (negative) -value else value;
}

/// HTML 2.3.4.2 "rules for parsing non-negative integers"; null is an error.
pub fn parseNonNegativeInteger(input: []const u8) ?i64 {
    // Steps 2-3.
    const value = parseInteger(input) orelse return null;
    // Step 4: "-0" is zero, not negative.
    if (value < 0) return null;
    // Step 5.
    return value;
}

/// HTML 2.3.4.3 "rules for parsing floating-point number values"; null is
/// an error.
///
/// Steps 1-14 find the number's digits, fraction and exponent; steps 15-18
/// round the exact value to the nearest double, ties to even, with 2^1024 as
/// the overflow point. That is IEEE 754 round-to-nearest, which
/// `std.fmt.parseFloat` computes exactly from the same digits - so this
/// collects them and hands it a normalized string, rather than accumulating
/// `value += digit / divisor` in floating point, which would round at every
/// digit.
pub fn parseFloatingPoint(input: []const u8) ?f64 {
    // Step 2.
    var position: usize = 0;
    // Steps 3-5 are carried as `negative`, `integer`, `fraction`, `exponent`.
    var negative = false;
    var integer: []const u8 = "";
    var fraction: []const u8 = "";
    var exponent: i64 = 0;
    // Step 6.
    while (position < input.len and isAsciiWhitespace(input[position])) position += 1;
    // Step 7.
    if (position >= input.len) return null;
    // Step 8.
    if (input[position] == '-') {
        negative = true;
        position += 1;
        if (position >= input.len) return null;
    } else if (input[position] == '+') {
        position += 1;
        if (position >= input.len) return null;
    }
    // Step 9: ".5" starts at the fraction, with a value of zero.
    const starts_with_fraction = input[position] == '.' and position + 1 < input.len and std.ascii.isDigit(input[position + 1]);
    if (!starts_with_fraction) {
        // Step 10.
        if (!std.ascii.isDigit(input[position])) return null;
        // Step 11.
        const start = position;
        while (position < input.len and std.ascii.isDigit(input[position])) position += 1;
        integer = input[start..position];
    }
    conversion: {
        // Step 12.
        if (position >= input.len) break :conversion;
        // Step 13, "fraction".
        if (input[position] == '.') {
            // 13.1.
            position += 1;
            // 13.2: nothing that continues a number follows the point.
            if (position >= input.len) break :conversion;
            const c = input[position];
            if (!std.ascii.isDigit(c) and c != 'e' and c != 'E') break :conversion;
            // 13.3 skips to step 14 for an exponent; 13.4-13.8 collect the
            // fraction's digits.
            if (std.ascii.isDigit(c)) {
                const start = position;
                while (position < input.len and std.ascii.isDigit(input[position])) position += 1;
                fraction = input[start..position];
                // 13.7.
                if (position >= input.len) break :conversion;
            }
        }
        // Step 14.
        if (input[position] == 'e' or input[position] == 'E') {
            // 14.1-14.2.
            position += 1;
            if (position >= input.len) break :conversion;
            // 14.3.
            var exponent_negative = false;
            if (input[position] == '-') {
                exponent_negative = true;
                position += 1;
                if (position >= input.len) break :conversion;
            } else if (input[position] == '+') {
                position += 1;
                if (position >= input.len) break :conversion;
            }
            // 14.4: "1e x" ignores the e.
            if (!std.ascii.isDigit(input[position])) break :conversion;
            // 14.5-14.6.
            var magnitude: i64 = 0;
            while (position < input.len and std.ascii.isDigit(input[position])) : (position += 1) {
                magnitude = magnitude *| 10 +| @as(i64, input[position] - '0');
            }
            exponent = if (exponent_negative) -magnitude else magnitude;
        }
    }

    // Steps 15-18. The exponent is clamped where it no longer changes the
    // result for any digit string shorter than the clamp.
    const clamped = std.math.clamp(exponent, -1_000_000, 1_000_000);
    // A number's text is on the stack; a longer one's on libc's heap - no
    // allocator is in reach of this leaf (an attribute value's parse), and
    // std.heap.page_allocator mapped a page per call (docs/lessons/
    // architecture-std-heap-page-allocator-maps-a-page-per-allocation.md).
    var fallback_buffer: [256]u8 = undefined;
    // direct-allocator: leaf attribute number parser (>256-byte overflow fallback over stack buffer; no Browser in reach)
    var fallback: std.heap.BufferFirstAllocator = .init(&fallback_buffer, std.heap.c_allocator);
    const allocator = fallback.allocator();
    const text = std.fmt.allocPrint(allocator, "{s}{s}.{s}e{d}", .{
        if (negative) "-" else "",
        if (integer.len > 0) integer else "0",
        if (fraction.len > 0) fraction else "0",
        clamped,
    }) catch return null;
    defer allocator.free(text);
    const value = std.fmt.parseFloat(f64, text) catch return null;
    // Step 17: 2^1024 and -2^1024 are errors.
    if (std.math.isInf(value)) return null;
    // Step 16: S has no -0.
    if (value == 0) return 0;
    // Step 18.
    return value;
}

/// ECMA-262 Number::toString(x) (radix 10): infra.number.numberToString.
pub const numberToString = infra.number.numberToString;
