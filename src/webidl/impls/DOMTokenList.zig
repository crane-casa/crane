//! Implementation for DOMTokenList interface
//!
//! Spec: https://dom.spec.whatwg.org/#interface-domtokenlist
//! WHATWG DOM Standard §7.1
//!
//! A DOMTokenList represents a set of space-separated tokens. It's used for
//! Element.classList to manage CSS classes.

const std = @import("std");
const runtime = @import("runtime");
const exception_text = runtime.exception_text;
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const webidl = @import("webidl");
const infra = @import("infra");
const InternalStateAccessor = @import("webidl").utils.InternalStateAccessor;
const dom = @import("dom");
const attribute_values = dom.attribute_values;
const DOMTokenList = interfaces.DOMTokenList;

pub const State = DOMTokenList.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
    SyntaxError,
    InvalidCharacterError,
};

/// Internal state for DOMTokenList implementation.
///
/// The token set is not stored: DOM's attribute change steps set it to the
/// associated attribute's value, parsed, whenever the attribute changes, so
/// it is always the current value's ordered set - which the value's record
/// keeps, split once per distinct value (dom.attribute_values.ClassNames,
/// lane nd2 batch 3; Blink's DOMTokenList reads the same SpaceSplitString
/// its element's class names are). A read takes the attribute's value id
/// and reads its token list; a change serializes the new set and sets the
/// attribute, whose change steps are the only update.
pub const InternalState = struct {
    allocator: std.mem.Allocator,

    /// Associated element (for attribute updates)
    element: ?*runtime.Instance = null,

    /// Associated attribute name (e.g., "class")
    attr_name: ?runtime.DOMString = null,

    /// It is "class".
    of_class: bool = false,

    /// Supported tokens (for supports() method)
    supported_tokens: ?[]const []const u8 = null,

    /// A list not associated with an element (Element's getters set a
    /// list's value before associating it): its value, a counted record of
    /// its Browser's attribute values, whose tokens are its set.
    own_value: attribute_values.ValueId = .empty,

    pub fn init(allocator: std.mem.Allocator) InternalState {
        return .{ .allocator = allocator };
    }

    pub fn deinit(self: *InternalState, scope: *runtime.BrowserScope) void {
        if (self.attr_name) |*attr| {
            attr.deinit(self.allocator);
        }
        attribute_values.release(scope, self.own_value);
        self.own_value = .empty;
    }
};

/// Get internal state from instance using shared accessor
const Accessor = InternalStateAccessor(InternalState, State, *runtime.Instance);

fn getInternal(instance: *runtime.Instance) ?*InternalState {
    return Accessor.get(instance);
}

/// The lists that an element keeps for the page - its classList, its relList, its part - which have no instance and no state
/// (codegen held_results.zig, "Kept objects"; GitHub #945): the views that its table names.
pub const kept_class = KeptList("class");
pub const kept_rel = KeptList("rel");
pub const kept_part = KeptList("part");

/// The members of the list that an element keeps of its attribute `name`: functions of the element, each the member of its name
/// without `kept_` of a list with an instance. The direct ones are of the node; `{}` says that the attribute has none of that name.
fn KeptList(comptime name: []const u8) type {
    return struct {
        const of_class = std.mem.eql(u8, name, "class");

        /// The list for the functions below that take one.
        fn listOf(element: *runtime.Instance) InternalState {
            return .{ .allocator = element.ctx.allocator, .element = element, .attr_name = runtime.DOMString.initInterned(name), .of_class = of_class };
        }

        pub fn kept_get_length(element: *runtime.Instance) anyerror!u32 {
            return lengthOf(&listOf(element), element);
        }

        pub fn kept_get_value(element: *runtime.Instance) anyerror!runtime.DOMString {
            return valueOf(&listOf(element), element);
        }

        pub fn kept_set_value(element: *runtime.Instance, value: runtime.DOMString) anyerror!void {
            try interfaces.Element.call_setAttributeNS(element, null, runtime.DOMString.initInterned(name), .{ .domstring = value });
        }

        pub fn kept_call_item(element: *runtime.Instance, index: u32) anyerror!?runtime.DOMString {
            return itemOf(&listOf(element), element, index);
        }

        pub fn kept_call_contains(element: *runtime.Instance, token: runtime.DOMString) anyerror!bool {
            return containsOf(&listOf(element), element, token);
        }

        pub fn kept_call_add(element: *runtime.Instance, tokens: []const runtime.DOMString) anyerror!void {
            var list = listOf(element);
            return addTo(&list, element, tokens);
        }

        pub fn kept_call_remove(element: *runtime.Instance, tokens: []const runtime.DOMString) anyerror!void {
            var list = listOf(element);
            return removeFrom(&list, element, tokens);
        }

        pub fn kept_call_toggle(element: *runtime.Instance, token: runtime.DOMString, force: webidl.Opt(bool)) anyerror!bool {
            var list = listOf(element);
            return toggleIn(&list, element, token, force);
        }

        pub fn kept_call_replace(element: *runtime.Instance, token: runtime.DOMString, newToken: runtime.DOMString) anyerror!bool {
            var list = listOf(element);
            return replaceIn(&list, element, token, newToken);
        }

        pub fn kept_call_supports(element: *runtime.Instance, token: runtime.DOMString) anyerror!bool {
            return isSupported(supportedTokens(element, name), token);
        }

        /// The token set, as `readForDirect` reads a list's.
        inline fn read(element: *const dom.NodeBase, set: *TokenSet) error{AskGeneric}!void {
            const attributes = dom.element_data.ofElement(element);
            const value = value: {
                if (comptime of_class) break :value attributes.classAttributeId();
                const index = attributes.indexOfStatic(comptime dom.attribute_names.comptimeLocalId(name)) orelse break :value .empty;
                break :value attributes.recordedValueIdAt(index);
            };
            set.readValue(value, attributes.scope) catch return error.AskGeneric;
        }

        pub fn kept_direct_length(element: *const dom.NodeBase) error{AskGeneric}!u32 {
            var set: TokenSet = .{};
            try read(element, &set);
            return @intCast(set.ids.len);
        }

        pub fn kept_direct_item(element: *const dom.NodeBase, index: u32) error{AskGeneric}!?[]const u8 {
            var set: TokenSet = .{};
            try read(element, &set);
            return if (index < set.ids.len) set.bytesAt(index) else null;
        }

        /// As `direct_value`: BORROWED from the element's attribute.
        pub fn kept_direct_value(element: *const dom.NodeBase) error{AskGeneric}![]const u8 {
            const attributes = dom.element_data.ofElement(element);
            // Not the class that selectors see: an SVG animation may give the element another.
            if (comptime of_class) return attributes.classAttributeValue();
            const index = attributes.indexOfStatic(comptime dom.attribute_names.comptimeLocalId(name)) orelse return "";
            return attributes.valueAt(index) orelse "";
        }

        pub fn kept_direct_contains(element: *const dom.NodeBase, token: *dom.CallText) error{AskGeneric}!bool {
            var set: TokenSet = .{};
            try read(element, &set);
            return set.indexOf(token.bytes()) != null;
        }

        // The writers are of a class list, as those of a list with an instance are.
        pub const kept_direct_add = if (of_class) addClasses else {};
        pub const kept_direct_remove = if (of_class) removeClasses else {};
        pub const kept_direct_toggle = if (of_class) toggleClass else {};
        pub const kept_direct_replace = if (of_class) replaceClass else {};
    };
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Code outside this impl associates a list through dom.token_lists.
    dom.token_lists.install(.{ .associate = &associateWithAttribute });
}

/// Initialize instance (creates the instance)
pub fn init(
    allocator: std.mem.Allocator,
    comptime StateType: type,
    vtable: *const runtime.VTable,
    ctx: runtime.Context,
) !*runtime.Instance {
    const instance = try runtime.Instance.init(allocator, StateType, vtable, ctx);
    errdefer runtime.Instance.deinit(instance);

    // Initialize internal state
    const state = instance.getState(StateType);
    const internal = try runtime.arenaOf(instance).create(InternalState);
    internal.* = InternalState.init(allocator);
    state.own._internal = internal;

    // Initialize length to 0
    state.own.length = 0;
    state.own.value = runtime.DOMString.initEmpty();

    return instance;
}

/// `dom.token_lists`' association: make `list` - just created, empty -
/// `element`'s token list for its `local_name` attribute (null namespace), as
/// a reflected DOMTokenList attribute's getter returns it (HTML 2.6.1). DOM's
/// "when a DOMTokenList object is created" steps - run the attribute change
/// steps with the attribute's current value - need nothing here: every read
/// takes the attribute's current value's tokens (`TokenSet`), and every
/// change sets the attribute.
fn associateWithAttribute(list: *runtime.Instance, element: *runtime.Instance, local_name: []const u8) anyerror!void {
    const internal = getInternal(list) orelse return error.InvalidState;
    const name = try runtime.DOMString.initDupe(internal.allocator, local_name);
    setElement(list, element, name);
    internal.supported_tokens = supportedTokens(element, local_name);
}

/// The supported tokens of `element`'s attribute `local_name` (DOM 7.1: "a set of supported tokens" that a specification can define
/// for a token list's associated attribute); null for one that defines none.
fn supportedTokens(element: *runtime.Instance, local_name: []const u8) ?[]const []const u8 {
    // HTML 2.5.8: the blocking attribute's supported tokens are the possible
    // blocking tokens. DOM validation ASCII-lowercases its input.
    if (std.mem.eql(u8, local_name, "blocking") and
        (element.stateAs(interfaces.HTMLScriptElement.State) != null or
            element.stateAs(interfaces.HTMLLinkElement.State) != null or
            element.stateAs(interfaces.HTMLStyleElement.State) != null)) return &.{"render"};
    // HTML link types this engine fetches, and expect, whose internal
    // resource link this engine processes (HTMLLinkElement's
    // processExpect: render-blocking until the target element is
    // parsed; html/dom/render-blocking/link-rel-expect-supported.html,
    // Safari 27.2 passes). Other supported rel tokens are a separate
    // link-type feature, not implied by token syntax.
    if (std.mem.eql(u8, local_name, "rel") and element.stateAs(interfaces.HTMLLinkElement.State) != null)
        return &.{ "stylesheet", "preload", "modulepreload", "prefetch", "preconnect", "dns-prefetch", "expect" };
    // HTML 4.6.1 and 4.10.3, SVG 2 16.4.1: of the link types allowed on
    // these, those that change how the hyperlink is followed or the form
    // submitted (HTMLIFrameElement's followHyperlink, html.forms.targetPolicy).
    if (std.mem.eql(u8, local_name, "rel") and
        (element.stateAs(interfaces.HTMLAnchorElement.State) != null or
            element.stateAs(interfaces.HTMLAreaElement.State) != null or
            element.stateAs(interfaces.HTMLFormElement.State) != null or
            element.stateAs(interfaces.SVGAElement.State) != null)) return &.{ "noreferrer", "noopener", "opener" };
    // HTML 4.8.5: the sandbox attribute's supported tokens are its
    // allowed values the user agent supports.
    if (std.mem.eql(u8, local_name, "sandbox") and element.stateAs(interfaces.HTMLIFrameElement.State) != null)
        return &dom.sandboxing.supported_tokens;
    return null;
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    const state = instance.getState(State);
    if (state.own._internal) |internal| {
        internal.deinit(runtime.BrowserScope.ofInstance(instance));

        // Return the block itself, not just what it points to.
        // `internal.deinit()` releases the strings and lists the state
        // OWNS; without this the state struct stays allocated for the
        // life of the process - measured at 208 bytes per discarded
        // element across the impls still doing it this way.
        runtime.arenaOf(instance).destroy(InternalState, internal);
        state.own._internal = null;
    }
    // NOTE: Do NOT call runtime.Instance.deinit() - GC layer handles slab freeing
}

/// Getter for length
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-length
pub fn get_length(instance: *runtime.Instance) anyerror!u32 {
    return lengthOf(getInternal(instance) orelse return 0, instance);
}

// In the functions named `...Of`, `owner` is an object of the list's realm, for its memory: the list, or the element that keeps it.

fn lengthOf(internal: *const InternalState, owner: *runtime.Instance) !u32 {
    var set: TokenSet = .{};
    try set.read(internal, owner);
    return @intCast(set.ids.len);
}

/// Getter for value: the serialize steps, "get an attribute value given the
/// element and the attribute name" - the attribute verbatim, "" when absent,
/// not the token set re-serialized (`class="a  b"` reads back "a  b").
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-value
pub fn get_value(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return valueOf(getInternal(instance) orelse return runtime.DOMString.initEmpty(), instance);
}

fn valueOf(internal: *const InternalState, owner: *runtime.Instance) !runtime.DOMString {
    const allocator = owner.ctx.allocator;
    const element = internal.element orelse {
        // Not associated (never, once created through an element): the set
        // itself is all there is.
        var set: TokenSet = .{};
        try set.read(internal, owner);
        var buffer: [256]u8 = undefined;
        var scratch: std.heap.BufferFirstAllocator = .init(&buffer, allocator);
        var tokens = try set.slices(scratch.allocator());
        defer tokens.deinit(scratch.allocator());
        const text = try serialize(allocator, tokens.items);
        return if (text.len == 0) runtime.DOMString.initEmpty() else runtime.DOMString.initOwned(text);
    };
    var value = try interfaces.Element.call_getAttributeNS(element, null, internal.attr_name.?) orelse
        return runtime.DOMString.initEmpty();
    defer value.deinit(element.ctx.allocator);
    return runtime.DOMString.initDupe(allocator, value.asSlice());
}

/// Setter for value: "set an attribute value for the associated element
/// using associated attribute's local name and the given value" - verbatim;
/// the token set follows through the attribute change steps.
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-value
///
/// A list not associated yet (Element's classList and part set their initial
/// value this way before `setElement`) takes the value as its own.
pub fn set_value(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    const internal = getInternal(instance) orelse return;
    const element = internal.element orelse return setOwnValue(internal, instance, value.asSlice());
    try interfaces.Element.call_setAttributeNS(element, null, internal.attr_name.?, .{ .domstring = value });
}

/// Operation: item(index)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-item
pub fn call_item(instance: *runtime.Instance, index: u32) anyerror!?runtime.DOMString {
    return itemOf(getInternal(instance) orelse return null, instance, index);
}

fn itemOf(internal: *const InternalState, owner: *runtime.Instance, index: u32) !?runtime.DOMString {
    var set: TokenSet = .{};
    try set.read(internal, owner);
    // Step 1: "If index is equal to or greater than this's token set's size,
    // then return null."
    if (index >= set.ids.len) return null;
    // Step 2: "Return this's token set[index]" - a copy: the caller frees
    // what it is handed, and the token stays its record's.
    return try runtime.DOMString.initDupe(owner.ctx.allocator, set.bytesAt(index));
}

/// Operation: contains(token)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-contains
pub fn call_contains(instance: *runtime.Instance, token: runtime.DOMString) anyerror!bool {
    return containsOf(getInternal(instance) orelse return false, instance, token);
}

fn containsOf(internal: *const InternalState, owner: *runtime.Instance, token: runtime.DOMString) !bool {
    var set: TokenSet = .{};
    try set.read(internal, owner);
    return set.indexOf(token.asSlice()) != null;
}

/// The token set, for a direct member (codegen direct_members.zig): an element's. A list with no element is the generic
/// callback's, and so is a value whose tokens could not be recorded.
fn readForDirect(state: *const State, set: *TokenSet) error{AskGeneric}!void {
    const internal = state.own._internal orelse return error.AskGeneric;
    set.readElement(internal, internal.element orelse return error.AskGeneric) catch return error.AskGeneric;
}

/// `get_value`, a direct member: what "this's serialize steps" get, BORROWED from the element's attribute.
pub fn direct_value(state: *const State) error{AskGeneric}![]const u8 {
    const internal = state.own._internal orelse return error.AskGeneric;
    const data = dom.element_data.of(internal.element orelse return error.AskGeneric) orelse return error.AskGeneric;
    // Not the class that selectors see: an SVG animation may give the element another.
    if (internal.of_class) return data.classAttributeValue();
    const name = (internal.attr_name orelse return error.AskGeneric).asSlice();
    return if (data.findAttribute(null, name)) |attribute| attribute.value else "";
}

/// `get_length`, a direct member.
pub fn direct_length(state: *const State) error{AskGeneric}!u32 {
    var set: TokenSet = .{};
    try readForDirect(state, &set);
    return @intCast(set.ids.len);
}

/// `call_item`, a direct member: BORROWED from the token's record.
pub fn direct_item(state: *const State, index: u32) error{AskGeneric}!?[]const u8 {
    var set: TokenSet = .{};
    try readForDirect(state, &set);
    return if (index < set.ids.len) set.bytesAt(index) else null;
}

/// `call_contains`, a direct member.
pub fn direct_contains(state: *const State, token: *dom.CallText) error{AskGeneric}!bool {
    var set: TokenSet = .{};
    try readForDirect(state, &set);
    return set.indexOf(token.bytes()) != null;
}

// `add`, `remove`, `toggle` and `replace`, direct writers (lane ins653, GitHub #653, #856): of an element's class list, where
// nobody is told of the attribute's change (dom.element_attributes.setClassDirectly, which asks). A page changes its classes a
// few at a time: classList.add('on'), classList.toggle('on', isOn). Blink's DOMTokenList does the four through one `Update`,
// whose serialized set is an AtomicString set as the attribute's value; so is this one, with the tokens compared by number.

/// The element whose class list this list is; of another attribute's, whose change has steps of its own, nothing is written here.
fn classElement(state: *State) error{AskGeneric}!*dom.NodeBase {
    const internal = state.own._internal orelse return error.AskGeneric;
    if (!internal.of_class) return error.AskGeneric;
    return dom.instance_bridge.getNodeBase(internal.element orelse return error.AskGeneric) orelse error.AskGeneric;
}

/// `call_add`, a direct member.
pub fn direct_add(state: *State, tokens: *const dom.CallTexts) error{AskGeneric}!void {
    return addClasses(try classElement(state), tokens);
}

fn addClasses(element: *dom.NodeBase, tokens: *const dom.CallTexts) error{AskGeneric}!void {
    _ = try writeTokens(element, .{ .first = tokens.first, .more = tokens }, .in, .always);
}

/// `call_remove`, a direct member.
pub fn direct_remove(state: *State, tokens: *const dom.CallTexts) error{AskGeneric}!void {
    return removeClasses(try classElement(state), tokens);
}

fn removeClasses(element: *dom.NodeBase, tokens: *const dom.CallTexts) error{AskGeneric}!void {
    _ = try writeTokens(element, .{ .first = tokens.first, .more = tokens }, .out, .always);
}

/// `call_toggle`, a direct member.
pub fn direct_toggle(state: *State, token: *dom.CallText, force: ?bool) error{AskGeneric}!bool {
    return toggleClass(try classElement(state), token, force);
}

fn toggleClass(element: *dom.NodeBase, token: *dom.CallText, force: ?bool) error{AskGeneric}!bool {
    // Steps 3 to 5: with a force, there is something to do where the token is not where it says; without one, always.
    return writeTokens(element, .{ .first = token }, if (force) |in| (if (in) .in else .out) else .other_way, .on_change);
}

/// `call_replace`, a direct member.
pub fn direct_replace(state: *State, token: *dom.CallText, new_token: *dom.CallText) error{AskGeneric}!bool {
    return replaceClass(try classElement(state), token, new_token);
}

fn replaceClass(element: *dom.NodeBase, token: *dom.CallText, new_token: *dom.CallText) error{AskGeneric}!bool {
    return writeTokens(element, .{ .first = token, .second = new_token }, .instead, .on_change);
}

/// The longest class attribute that is written directly.
const direct_capacity = 512;

/// The texts of a call.
const GivenTexts = struct {
    first: *dom.CallText,
    second: ?*dom.CallText = null,
    /// All of them, of a call that has any number.
    more: ?*const dom.CallTexts = null,
};

/// What a call does with the tokens it is given: they are in the set at the end, or out of it; the one is where it was not; or
/// the second is in the first one's place.
const Way = enum { in, out, other_way, instead };

/// What the member answers: whether the token is in the set at the end, and of `.instead` whether it was. This function declares
/// the new value's stack buffer and nothing else, unfilled: ReleaseSafe's 0xAA fill would write 512 bytes for every change of a
/// class (the user's approval, 2026-11-06 18:04 UTC: "ok to turn off ReleaseSafe's safety around the buffer"). writeTokensWith,
/// which uses it, keeps every check, and reads the part it has just written, whole.
fn writeTokens(element: *dom.NodeBase, texts: GivenTexts, way: Way, steps: enum { always, on_change }) error{AskGeneric}!bool {
    @setRuntimeSafety(false);
    var buffer: [direct_capacity]u8 = undefined;
    return writeTokensWith(&buffer, element, &texts, way, steps == .always);
}

/// The tokens of a call, by number, each with one count of its record.
const GivenTokens = struct {
    ids: [dom.call_lists.most]attribute_values.ValueId = undefined,
    count: usize = 0,

    inline fn items(self: *const GivenTokens) []const attribute_values.ValueId {
        return self.ids[0..self.count];
    }

    /// The first step of every member throws for a text that is empty or has whitespace in it: for one that is no token.
    inline fn take(self: *GivenTokens, scope: *runtime.BrowserScope, text: *dom.CallText) error{AskGeneric}!void {
        const id = attribute_values.internText(scope, text) catch return error.AskGeneric;
        self.ids[self.count] = id;
        self.count += 1;
        if (!id.isOneToken()) return error.AskGeneric;
    }

    noinline fn takeMore(self: *GivenTokens, scope: *runtime.BrowserScope, texts: *const GivenTexts) error{AskGeneric}!void {
        if (texts.second) |second| return self.take(scope, second);
        const more = texts.more.?;
        for (1..more.count) |at| try self.take(scope, more.textAt(at) orelse return error.AskGeneric);
    }

    inline fn release(self: *const GivenTokens, scope: *runtime.BrowserScope) void {
        for (self.items()) |id| attribute_values.release(scope, id);
    }
};

fn writeTokensWith(buffer: *[direct_capacity]u8, element: *dom.NodeBase, texts: *const GivenTexts, asked: Way, always: bool) error{AskGeneric}!bool {
    const attributes = dom.element_data.ofElement(element);
    const scope = attributes.scope;
    var given: GivenTokens = .{};
    defer given.release(scope);
    try given.take(scope, texts.first);
    if (texts.second != null or (texts.more != null and texts.more.?.count > 1)) try given.takeMore(scope, texts);
    const tokens = given.items();
    var set: TokenSet = .{};
    set.readValue(attributes.classAttributeId(), scope) catch return error.AskGeneric;
    var way = asked;
    if (!always) {
        const there = isAmong(set.ids, tokens[0]);
        if (way == .other_way) way = if (there) .out else .in;
        // It is where it should be; and `replace` step 3: "If this's token set does not contain token, then return false."
        if (there == (way == .in)) return there;
    }

    // The update steps. Step 1: "If get an attribute by namespace and local name given null, set's attribute name, and set's
    // element returns null and set's token set is empty, then return."
    const class = comptime dom.attribute_names.comptimeLocalId("class");
    if (way == .out and set.ids.len == 0 and attributes.indexOfStatic(class) == null) return false;
    // Step 2, the ordered set serializer: the tokens joined by a space.
    const table = attribute_values.classTable(scope) orelse return error.AskGeneric;
    var len: usize = 0;
    var replaced = false;
    for (set.ids) |each| {
        var token = each;
        if (way != .in and isAmong(tokens, each)) {
            // Infra's "replace" in an ordered set: the first of the two becomes the new one, and any other goes.
            if (way == .out or replaced) continue;
            replaced = true;
            token = tokens[1];
        }
        len = join(buffer, len, table.bytesOf(token)) orelse return error.AskGeneric;
    }
    if (way == .in) for (tokens, 0..) |token, at| {
        if (isAmong(set.ids, token) or isAmong(tokens[0..at], token)) continue;
        len = join(buffer, len, table.bytesOf(token)) orelse return error.AskGeneric;
    };
    const value = attribute_values.intern(scope, buffer[0..len]) catch return error.AskGeneric;
    dom.element_attributes.setClassDirectly(element, value) catch {
        attribute_values.release(scope, value);
        return error.AskGeneric;
    };
    return way != .out;
}

inline fn isAmong(tokens: []const attribute_values.ValueId, token: attribute_values.ValueId) bool {
    // One token is what nearly every call gives, and it is asked for each token of the set.
    if (tokens.len == 1) return tokens[0] == token;
    return std.mem.indexOfScalar(attribute_values.ValueId, tokens, token) != null;
}

/// `token` after the `len` bytes that `buffer` has, behind a space if there are any: how many it has then, or null for no room.
inline fn join(buffer: *[direct_capacity]u8, len: usize, token: []const u8) ?usize {
    var at = len;
    if (at + 1 + token.len > buffer.len) return null;
    if (at != 0) {
        buffer[at] = ' ';
        at += 1;
    }
    @memcpy(buffer[at..][0..token.len], token);
    return at + token.len;
}

/// Operation: add(tokens...)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-add
pub fn call_add(instance: *runtime.Instance, tokens: []const runtime.DOMString) anyerror!void {
    return addTo(getInternal(instance) orelse return, instance, tokens);
}

fn addTo(internal: *InternalState, owner: *runtime.Instance, tokens: []const runtime.DOMString) !void {
    // Step 1: every token is validated before any is added.
    for (tokens) |token| try validateToken(token.asSlice());
    var edit: Edit = undefined;
    try edit.begin(internal, owner);
    defer edit.end();
    // Step 2: append each to the set.
    for (tokens) |token| try edit.append(token.asSlice());
    // Step 3.
    try edit.runUpdateSteps();
}

/// Operation: remove(tokens...)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-remove
pub fn call_remove(instance: *runtime.Instance, tokens: []const runtime.DOMString) anyerror!void {
    return removeFrom(getInternal(instance) orelse return, instance, tokens);
}

fn removeFrom(internal: *InternalState, owner: *runtime.Instance, tokens: []const runtime.DOMString) !void {
    // Step 1: every token is validated before any is removed.
    for (tokens) |token| try validateToken(token.asSlice());
    var edit: Edit = undefined;
    try edit.begin(internal, owner);
    defer edit.end();
    // Step 2: remove each from the set.
    for (tokens) |token| edit.remove(token.asSlice());
    // Step 3.
    try edit.runUpdateSteps();
}

/// Operation: toggle(token, force?)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-toggle
pub fn call_toggle(instance: *runtime.Instance, token: runtime.DOMString, force: webidl.Opt(bool)) anyerror!bool {
    return toggleIn(getInternal(instance) orelse return false, instance, token, force);
}

fn toggleIn(internal: *InternalState, owner: *runtime.Instance, token: runtime.DOMString, force: webidl.Opt(bool)) !bool {
    // Steps 1-2, whatever the set holds.
    try validateToken(token.asSlice());
    var edit: Edit = undefined;
    try edit.begin(internal, owner);
    defer edit.end();
    // Step 3.
    if (edit.indexOf(token.asSlice()) != null) {
        // 3.1: "If force is either not given or is false, then remove token,
        // run the update steps and return false."
        if (!force.was_passed or !force.value) {
            edit.remove(token.asSlice());
            try edit.runUpdateSteps();
            return false;
        }
        // 3.2 - with no update steps, for web compatibility.
        return true;
    }
    // Step 4.
    if (!force.was_passed or force.value) {
        try edit.append(token.asSlice());
        try edit.runUpdateSteps();
        return true;
    }
    // Step 5.
    return false;
}

/// Operation: replace(token, newToken)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-replace
pub fn call_replace(instance: *runtime.Instance, token: runtime.DOMString, newToken: runtime.DOMString) anyerror!bool {
    return replaceIn(getInternal(instance) orelse return false, instance, token, newToken);
}

fn replaceIn(internal: *InternalState, owner: *runtime.Instance, token: runtime.DOMString, newToken: runtime.DOMString) !bool {
    const old = token.asSlice();
    const new = newToken.asSlice();
    // Steps 1-2.
    if (old.len == 0 or new.len == 0) return emptyToken();
    try validateToken(old);
    try validateToken(new);
    var edit: Edit = undefined;
    try edit.begin(internal, owner);
    defer edit.end();
    // Step 3.
    const at_old = edit.indexOf(old) orelse return false;
    // Step 4: Infra "replace" in an ordered set - the first of token and
    // newToken becomes newToken, and every other instance of either goes.
    const first = @min(at_old, edit.indexOf(new) orelse std.math.maxInt(usize));
    edit.tokens.items[first] = new;
    var i: usize = first + 1;
    while (i < edit.tokens.items.len) {
        const t = edit.tokens.items[i];
        if (std.mem.eql(u8, t, old) or std.mem.eql(u8, t, new)) {
            _ = edit.tokens.orderedRemove(i);
        } else i += 1;
    }
    // Step 5.
    try edit.runUpdateSteps();
    // Step 6.
    return true;
}

/// Operation: supports(token)
/// Spec: https://dom.spec.whatwg.org/#dom-domtokenlist-supports
pub fn call_supports(instance: *runtime.Instance, token: runtime.DOMString) anyerror!bool {
    const internal = getInternal(instance) orelse return false;
    return isSupported(internal.supported_tokens, token);
}

/// The validation steps for `token`, of an attribute whose supported tokens are
/// `supported`: a TypeError where it defines none, else whether the token, in
/// ASCII lowercase, is one of them.
/// Spec: https://dom.spec.whatwg.org/#concept-domtokenlist-validation
fn isSupported(supported: ?[]const []const u8, token: runtime.DOMString) error{TypeError}!bool {
    for (supported orelse return error.TypeError) |each| if (std.ascii.eqlIgnoreCase(each, token.asSlice())) return true;
    return false;
}

// ============================================================================
// Internal helper functions
// ============================================================================

/// The token set as it is now: the ordered set parser over the associated
/// attribute's value - DOM's attribute change steps: "If localName is set's
/// attribute name, namespace is null, and value is null, then empty token
/// set. Otherwise, if localName is set's attribute name and namespace is
/// null, then set set's token set to value, parsed" - read from the value
/// record's token list (lane nd2 batch 3), or from the list's own value
/// while it has no element. Borrowed: valid until the attribute (or the own
/// value) next changes - read it all before setting the attribute.
const TokenSet = struct {
    table: ?*attribute_values.Table = null,
    ids: []const attribute_values.ValueId = &.{},
    /// A one-token value is its own token.
    one: [1]attribute_values.ValueId = undefined,

    /// Read in place: `ids` may point into this TokenSet.
    fn read(self: *TokenSet, internal: *const InternalState, owner: *runtime.Instance) !void {
        self.* = .{};
        if (internal.element) |element| return self.readElement(internal, element);
        return self.readValue(internal.own_value, runtime.BrowserScope.ofInstance(owner));
    }

    /// `read` for the list of `element`'s attribute.
    fn readElement(self: *TokenSet, internal: *const InternalState, element: *runtime.Instance) !void {
        const data = dom.element_data.of(element) orelse return;
        // The class attribute through its header index (lane nd2 N3).
        if (internal.of_class) return self.readValue(data.classAttributeId(), data.scope);
        const name = (internal.attr_name orelse return).asSlice();
        return self.readValue(data.findValueId(null, name) orelse .empty, data.scope);
    }

    fn readValue(self: *TokenSet, value: attribute_values.ValueId, scope: *runtime.BrowserScope) !void {
        if (value == .empty) return;
        const table = attribute_values.classTable(scope) orelse return;
        self.table = table;
        if (value.isOneToken()) {
            self.one[0] = value;
            self.ids = &self.one;
        } else {
            self.ids = (try table.classNames(value)).tokens();
        }
    }

    fn bytesAt(self: *const TokenSet, index: usize) []const u8 {
        return self.table.?.bytesOf(self.ids[index]);
    }

    fn indexOf(self: *const TokenSet, token: []const u8) ?usize {
        for (0..self.ids.len) |i| {
            if (std.mem.eql(u8, self.bytesAt(i), token)) return i;
        }
        return null;
    }

    /// The tokens' bytes, in order, borrowed from their records.
    fn slices(self: *const TokenSet, allocator: std.mem.Allocator) !std.ArrayListUnmanaged([]const u8) {
        var list: std.ArrayListUnmanaged([]const u8) = .empty;
        errdefer list.deinit(allocator);
        try list.ensureTotalCapacity(allocator, self.ids.len);
        for (0..self.ids.len) |i| list.appendAssumeCapacity(self.bytesAt(i));
        return list;
    }
};

/// A change to the token set: its tokens' bytes, borrowed from their records
/// (which nothing frees before `runUpdateSteps` sets the attribute), edited
/// as Infra's ordered set, then serialized into the attribute.
const Edit = struct {
    internal: *InternalState,
    owner: *runtime.Instance,
    buffer: [16 * @sizeOf([]const u8)]u8,
    scratch: std.heap.BufferFirstAllocator,
    tokens: std.ArrayListUnmanaged([]const u8),

    /// In place: `scratch` points into `buffer`.
    fn begin(self: *Edit, internal: *InternalState, owner: *runtime.Instance) !void {
        self.internal = internal;
        self.owner = owner;
        self.scratch = .init(&self.buffer, internal.allocator);
        var set: TokenSet = .{};
        try set.read(internal, owner);
        self.tokens = try set.slices(self.scratch.allocator());
    }

    fn end(self: *Edit) void {
        self.tokens.deinit(self.scratch.allocator());
    }

    fn indexOf(self: *const Edit, token: []const u8) ?usize {
        for (self.tokens.items, 0..) |t, i| {
            if (std.mem.eql(u8, t, token)) return i;
        }
        return null;
    }

    /// Infra "append" to an ordered set: nothing if it is already there.
    /// The token is the caller's, alive for the call.
    fn append(self: *Edit, token: []const u8) !void {
        if (self.indexOf(token) != null) return;
        try self.tokens.append(self.scratch.allocator(), token);
    }

    fn remove(self: *Edit, token: []const u8) void {
        const i = self.indexOf(token) orelse return;
        _ = self.tokens.orderedRemove(i);
    }

    /// The update steps.
    /// Spec: https://dom.spec.whatwg.org/#concept-dtl-update
    fn runUpdateSteps(self: *Edit) !void {
        const internal = self.internal;
        var buffer: [256]u8 = undefined;
        var scratch: std.heap.BufferFirstAllocator = .init(&buffer, internal.allocator);
        // Step 2's serializer, first: the tokens are borrowed from the
        // value's records, which setting the attribute may free.
        const text = try serialize(scratch.allocator(), self.tokens.items);
        defer scratch.allocator().free(text);
        const element = internal.element orelse return setOwnValue(internal, self.owner, text);
        const name = internal.attr_name orelse return;
        // Step 1: "If get an attribute by namespace and local name given
        // null, set's attribute name, and set's element returns null and
        // set's token set is empty, then return." - remove() on an element
        // with no class attribute does not create one.
        if (self.tokens.items.len == 0) {
            if (!try interfaces.Element.call_hasAttributeNS(element, null, name)) return;
        }
        // Step 2: "Set an attribute value given set's element, set's
        // attribute name, and the result of running the ordered set
        // serializer for set's token set."
        try interfaces.Element.call_setAttributeNS(element, null, name, .{ .domstring = runtime.DOMString.initInterned(text) });
    }
};

/// A list with no element takes `value` as its own (its set is `value`,
/// parsed).
fn setOwnValue(internal: *InternalState, instance: *runtime.Instance, value: []const u8) !void {
    const scope = runtime.BrowserScope.ofInstance(instance);
    const id = try attribute_values.intern(scope, value);
    attribute_values.release(scope, internal.own_value);
    internal.own_value = id;
}

/// Infra's ASCII whitespace.
const ascii_whitespace = " \t\n\r\x0c";

/// Steps 1-2 of add, remove, toggle and replace for one token.
fn validateToken(token: []const u8) !void {
    if (token.len == 0) return emptyToken();
    if (std.mem.indexOfAny(u8, token, ascii_whitespace) != null) return exception_text.failWith(error.InvalidCharacterError, "The token {f} has white space in it.", .{exception_text.quoted(token)});
}

fn emptyToken() error{SyntaxError} {
    return exception_text.fail(error.SyntaxError, "A token must not be empty.");
}

/// The ordered set serializer: the tokens joined by single spaces.
fn serialize(allocator: std.mem.Allocator, tokens: []const []const u8) ![]u8 {
    var len: usize = 0;
    for (tokens, 0..) |token, i| len += token.len + @intFromBool(i > 0);
    const out = try allocator.alloc(u8, len);
    var at: usize = 0;
    for (tokens, 0..) |token, i| {
        if (i > 0) {
            out[at] = ' ';
            at += 1;
        }
        @memcpy(out[at..][0..token.len], token);
        at += token.len;
    }
    return out;
}

/// Set the associated element and attribute (`associateWithAttribute`).
fn setElement(instance: *runtime.Instance, element: ?*runtime.Instance, attr_name: ?runtime.DOMString) void {
    const internal = getInternal(instance) orelse return;
    internal.element = element;
    internal.attr_name = attr_name;
    internal.of_class = if (attr_name) |name| std.mem.eql(u8, name.asSlice(), "class") else false;
    // The set is the element's attribute's from now on.
    if (element != null) {
        attribute_values.release(runtime.BrowserScope.ofInstance(instance), internal.own_value);
        internal.own_value = .empty;
    }
}
