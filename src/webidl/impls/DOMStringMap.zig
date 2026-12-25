//! Implementation for DOMStringMap interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const dom = @import("dom");
const DOMStringMap = interfaces.DOMStringMap;
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;

pub const State = DOMStringMap.State;

pub const ImplError = error{
    NotImplemented,
};

/// The map's associated element (HTML 3.2.6.6).
pub const InternalState = struct {
    element: *runtime.Instance,
};

const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Accessor.get(instance);
}

/// The element whose data-* attributes this map is, given at construction
/// (HTMLElement's dataset getter): HTML's DOMStringMap "has an associated
/// element".
pub const construction_args = .{"element"};

/// DOMStringMap's own construction steps: its state, when its element is
/// given (a map with none has no state, as before).
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = StateType;
    if (!@hasField(@TypeOf(args), "element")) return;
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = .{ .element = args.element };
    instance.getState(State).own._internal = internal;
}

/// DOMStringMap's own teardown.
pub fn deinitOwn(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        runtime.arenaOf(instance).destroy(InternalState, internal);
        state.own._internal = null;
    }
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621)
// ----------------------------------------------------------------------------

/// `map[name]`: "the value component of the name-value pair whose name component is name in the list returned from getting
/// the DOMStringMap's name-value pairs". The pairs are the element's data attributes in their order, so this is the first
/// attribute that makes this name, compared letter by letter: no pair is written out. Null for a name the map has not.
pub fn direct_getter(state: *const State, name: *dom.CallText) error{AskGeneric}!?[]const u8 {
    const internal = state.own._internal orelse return error.AskGeneric;
    return kept_direct_getter(dom.node_base.ofState(internal.element.state), name);
}

/// The same of the map that `element` keeps with no instance.
pub inline fn kept_direct_getter(element: *const dom.NodeBase, name: *dom.CallText) error{AskGeneric}!?[]const u8 {
    const attributes = dom.element_data.ofElement(element);
    var index: usize = 0;
    while (attributes.nameAt(index)) |attribute| : (index += 1) {
        if (!makesName(attribute.local_name, name.bytes())) continue;
        // Its value is asked for by its whole name (call_getter), which is another one.
        if (attribute.prefix != null) return error.AskGeneric;
        return attributes.valueAt(index).?;
    }
    return null;
}

/// Whether the attribute `attribute` is the name-value pair `name`: "data-", then `name` with "-" and the lower case letter
/// for each ASCII upper alpha. An attribute with an upper alpha is none, and neither is a name with "-" before a lower
/// alpha, which every pair has as an upper one. It is `toCamelCase` read from its result
/// (tests/html/bind621_named_members_test.zig compares the two over a page's changes).
fn makesName(attribute: []const u8, name: []const u8) bool {
    const prefix = "data-";
    if (attribute.len < prefix.len + name.len or !std.mem.eql(u8, attribute[0..prefix.len], prefix)) return false;
    var at: usize = prefix.len;
    var after_hyphen = false;
    for (name) |letter| {
        if (std.ascii.isUpper(letter)) {
            if (attribute.len - at < 2 or attribute[at] != '-' or attribute[at + 1] != std.ascii.toLower(letter)) return false;
            at += 2;
        } else {
            if (at == attribute.len or attribute[at] != letter or (after_hyphen and std.ascii.isLower(letter))) return false;
            at += 1;
        }
        after_hyphen = letter == '-';
    }
    return at == attribute.len;
}

/// `map[name] = value`, HTML 3.2.6.6: the attribute's name is made in the call, and the element's own direct writer sets it
/// (Element.direct_setAttribute), a [CEReactions] step or an observer that would hear of it being the generic setter's.
pub fn direct_setter(state: *const State, name: *dom.CallText, value: *dom.CallText) error{AskGeneric}!void {
    const internal = state.own._internal orelse return error.AskGeneric;
    return kept_direct_setter(dom.node_base.ofState(internal.element.state), name, value);
}

/// The same of the map that `element` keeps with no instance.
pub fn kept_direct_setter(element: *const dom.NodeBase, name: *dom.CallText, value: *dom.CallText) error{AskGeneric}!void {
    var attribute: dom.CallText.Kept(longest_attribute) = undefined;
    const length = writeAttributeName(name.bytes(), &attribute.room) orelse return error.AskGeneric;
    attribute.text = .about(attribute.room[0..length]);
    // Step 4 is the writer's to ask: whether the name is an attribute's.
    return dom.element_attributes.setNamedDirectly(@constCast(element), &attribute.text, value);
}

/// The longest attribute name made in a call: a name the binding hands a direct member is 32 bytes at most, each of them two
/// here when it is an upper alpha.
const longest_attribute = "data-".len + 2 * 32;

/// Steps 1 to 3: "data-", then `name` with "-" and the lower case letter for each ASCII upper alpha, into `room`. How many
/// bytes that is; null for a name step 1 throws for, with "-" before a lower alpha, and for one `room` has no room for.
fn writeAttributeName(name: []const u8, room: *[longest_attribute]u8) ?usize {
    const prefix = "data-";
    room[0..prefix.len].* = prefix.*;
    var at: usize = prefix.len;
    var after_hyphen = false;
    for (name) |letter| {
        if (room.len - at < 2) return null;
        if (std.ascii.isUpper(letter)) {
            room[at] = '-';
            at += 1;
        } else if (after_hyphen and std.ascii.isLower(letter)) return null;
        room[at] = std.ascii.toLower(letter);
        at += 1;
        after_hyphen = letter == '-';
    }
    return at;
}

/// Get supported property names for named property enumeration.
/// Per HTML spec §2.4.2.4: data-* attributes converted to camelCase.
pub fn getSupportedPropertyNames(instance: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    const internal = getInternal(instance) orelse return &[_]runtime.DOMString{};
    return kept_getSupportedPropertyNames(internal.element, allocator);
}

/// The names of the map of `element`.
pub fn kept_getSupportedPropertyNames(element: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    const elem_internal = dom.element_data.of(element) orelse return &[_]runtime.DOMString{};

    var names: std.ArrayListUnmanaged(runtime.DOMString) = .empty;
    errdefer {
        for (names.items) |*n| n.deinit(allocator);
        names.deinit(allocator);
    }

    var iter = elem_internal.attributeIterator();
    while (iter.nextName()) |entry| {
        const local_name = entry.local_name;
        // Check if attribute name starts with "data-" and contains no uppercase letters
        if (std.mem.startsWith(u8, local_name, "data-")) {
            var has_uppercase = false;
            for (local_name) |c| {
                if (std.ascii.isUpper(c)) {
                    has_uppercase = true;
                    break;
                }
            }
            if (has_uppercase) continue;

            // Remove "data-" prefix
            const name = local_name[5..];

            // Convert to camelCase
            // Spec: "If name does not contain a hyphen followed by a lowercase, append name.
            // Otherwise, convert to camelCase."
            const camel_name = try toCamelCase(allocator, name);
            const dom_str = runtime.DOMString.initOwned(camel_name);
            try names.append(allocator, dom_str);
        }
    }

    return names.toOwnedSlice(allocator);
}

/// HTML 3.2.6.6, the name-value pairs of a DOMStringMap, step 3: each "-" that an ASCII lower alpha follows goes, and that letter becomes
/// upper case. In one block of the name's own length.
fn toCamelCase(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    var hyphens: usize = 0;
    if (name.len > 1) for (name[0 .. name.len - 1], name[1..]) |character, next| {
        hyphens += @intFromBool(character == '-' and std.ascii.isLower(next));
    };
    const result = try allocator.alloc(u8, name.len - hyphens);
    var from: usize = 0;
    for (result) |*to| {
        if (name[from] == '-' and from + 1 < name.len and std.ascii.isLower(name[from + 1])) {
            to.* = std.ascii.toUpper(name[from + 1]);
            from += 2;
        } else {
            to.* = name[from];
            from += 1;
        }
    }
    return result;
}

/// Convert camelCase name to hyphenated attribute name (data-*)
fn toHyphenated(allocator: std.mem.Allocator, name: []const u8) ![]u8 {
    var result: std.ArrayList(u8) = .empty;
    defer result.deinit(allocator);

    // Prefix with "data-"
    try result.appendSlice(allocator, "data-");

    for (name) |c| {
        if (std.ascii.isUpper(c)) {
            try result.append(allocator, '-');
            try result.append(allocator, std.ascii.toLower(c));
        } else {
            try result.append(allocator, c);
        }
    }
    return result.toOwnedSlice(allocator);
}

/// Named property getter - WebIDL getter DOMString (DOMString name)
/// Per HTML spec §2.4.2.4: Returns the value of the data-* attribute with the given camelCase name.
/// Note: Per WebIDL spec, this is only called when the property exists (interceptor checks first).
pub fn call_getter(instance: *runtime.Instance, name: runtime.DOMString) !runtime.DOMString {
    const internal = getInternal(instance) orelse return error.InvalidState;
    return kept_call_getter(internal.element, name);
}

/// The same of the map of `element`: of the one it keeps with no instance (codegen held_results.zig, "Kept objects"), and of any other.
pub fn kept_call_getter(element: *runtime.Instance, name: runtime.DOMString) anyerror!runtime.DOMString {
    // Convert camelCase name to hyphenated attribute name
    const allocator = runtime.allocatorOf(element);
    const attr_name = try toHyphenated(allocator, name.asSlice());
    defer allocator.free(attr_name);

    // Get the attribute value from the element
    const attr_dom_str = runtime.DOMString.initInterned(attr_name);
    const value = try interfaces.Element.call_getAttribute(element, attr_dom_str);

    // Return empty string if attribute doesn't exist (shouldn't happen if interceptor checks first)
    return value orelse runtime.DOMString.initEmpty();
}

/// Named property setter - WebIDL setter void (DOMString name, DOMString value)
/// Per HTML spec §2.4.2.4: Sets the data-* attribute with the given camelCase name.
pub fn call_setter(instance: *runtime.Instance, name: runtime.DOMString, value: runtime.DOMString) !void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    return kept_call_setter(internal.element, name, value);
}

/// The same of the map of `element`, as `kept_call_getter`.
pub fn kept_call_setter(element: *runtime.Instance, name: runtime.DOMString, value: runtime.DOMString) anyerror!void {
    // HTML DOMStringMap setter step 1: reject a hyphen followed by an ASCII
    // lower alpha before converting or validating the attribute name.
    // Blink DatasetDOMStringMap::SetItem checks IsValidPropertyName first.
    const property = name.asSlice();
    for (property, 0..) |character, index| {
        if (character == '-' and index + 1 < property.len and std.ascii.isLower(property[index + 1]))
            return runtime.exception_text.failWith(error.SyntaxError, "{f} has a hyphen before a lowercase letter, which stands for the uppercase one.", .{runtime.exception_text.quoted(property)});
    }

    // Steps 2–3: ASCII uppercase becomes hyphen + lowercase; prefix data-.
    const allocator = runtime.allocatorOf(element);
    const attr_name = try toHyphenated(allocator, property);
    defer allocator.free(attr_name);

    // Step 4 uses DOM's attribute-local-name grammar, not the XML Name grammar.
    try dom.names.checkAttributeLocalName(attr_name);

    // Step 5: DOM's "set an attribute value" defaults to a null namespace.
    // HTML 177b8a506931 (2016-05-19) made this explicit; Firefox passes
    // custom-attrs.html, while Blink/WebKit still use setAttribute. Follow
    // the newer spec already shipped by Firefox (golden rule 2).
    // https://github.com/whatwg/html/commit/177b8a506931a51ecaeae71d4518431ee01ce783
    // https://wpt.fyi/results/html/dom/elements/global-attributes/custom-attrs.html
    try dom.element_attributes.set(element, attr_name, value.asSlice(), .{});
}

/// Named property deleter - WebIDL deleter void (DOMString name)
/// Per HTML spec §2.4.2.4: Removes the data-* attribute with the given camelCase name.
pub fn call_deleter(instance: *runtime.Instance, name: runtime.DOMString) !void {
    const internal = getInternal(instance) orelse return error.InvalidState;
    return kept_call_deleter(internal.element, name);
}

/// The same of the map of `element`, as `kept_call_getter`.
pub fn kept_call_deleter(element: *runtime.Instance, name: runtime.DOMString) anyerror!void {
    // Convert camelCase name to hyphenated attribute name
    const allocator = runtime.allocatorOf(element);
    const attr_name = try toHyphenated(allocator, name.asSlice());
    defer allocator.free(attr_name);

    // Remove the attribute from the element
    const attr_dom_str = runtime.DOMString.initInterned(attr_name);
    try interfaces.Element.call_removeAttribute(element, attr_dom_str);
}
