//! Implementation for HTMLScriptElement interface
//!
//! Spec: https://html.spec.whatwg.org/multipage/scripting.html#the-script-element
//! HTML Standard §4.12.1
//!
//! The script element allows authors to include dynamic script and data blocks
//! in their documents. This implementation handles the internal state required
//! for script preparation and execution per the HTML specification.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLScriptElement = interfaces.HTMLScriptElement;

// DOM mutation seam, for the post-connection steps below.
const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;
const NodeBase = dom_module.NodeBase;

const log = std.log.scoped(.html_script_element);

pub const State = HTMLScriptElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
    OutOfMemory,
};

// The script element's processing-model state - its type and result, and
// the flags "prepare the script element" reads and sets - is defined in
// html/script_element.zig, where html's processing model can see it too.
// This impl keeps one per element (in its registry block, from when it is
// needed to the element's end) and installs the hook that reaches it.
const script_element_state = @import("html").script_element;

/// The processing model's states of a Browser's script elements: those that a document may wait for (`scriptsDelayLoadEvent`).
const Registry = runtime.InstanceRegistry(.html_script_element, script_element_state.State);

/// Internal state for HTMLScriptElement: the script element's state, and this
/// kind's DOM steps. Kept by value in the element's own State (runtime.OwnState).
///
/// Made when something is first written there (`getInternal`): a parser marks the element, it comes to a document, its script text
/// is set, its async goes. A script that a page makes and gives its source has none yet.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
pub const InternalState = struct {
    pub const embedded_in_state = true;
    pub const plain_teardown: dom_module.plain_teardown.Level = .{ .ended_by = &endState };

    /// "Force async" while the element has no `script`. A page says `script.async = true` of nearly every script it makes, and
    /// of most it says nothing else before the element comes to a document.
    force_async: bool = true,
    /// The processing model's, 900 bytes of the Browser's arena, which `Registry` has. OWNED.
    script: ?*script_element_state.State = null,

    /// Its post-connection, children changed, removing and cloning steps, this
    /// kind's own (dom.node_steps; lane ins653, [ruling ins653-8]): the script
    /// element state is html's, so the steps are declared on this wrapper,
    /// which only this kind has. A script element that becomes connected must
    /// run "prepare the script element", and one whose children change may
    /// too; a clone of one must not run again (its cloning steps copy
    /// "already started", HTML 4.12.1.1).
    pub const node_steps: dom_module.node_steps.Steps = .{
        .post_connection = &scriptPostConnectionStepsCallback,
        .children_changed = &scriptChildrenChangedCallback,
        .children_changed_in_clone = .once,
        .removing = &scriptRemovingStepsCallback,
        .cloning = &cloningSteps,
        .attribute_changed = .ofQuiet(Stepped, attributeChangeSteps, changesQuietly),
    };
};

const Own = runtime.OwnState(State, InternalState);

fn ownOf(instance: *runtime.Instance) ?*InternalState {
    if (Own.get(instance)) |made| return made;
    const own = Own.create(instance) catch return null;
    own.* = .{};
    return own;
}

/// The script element state of `instance`, made now where it has none - also what
/// `script_element.of` answers, for html's script processing model. Null for
/// what is no HTML script element, and without memory.
fn getInternal(instance: *runtime.Instance) ?*script_element_state.State {
    const own = ownOf(instance) orelse return null;
    if (own.script) |made| return made;
    const script = Registry.createIn(instance, runtime.arenaOf(instance)) catch return null;
    script.* = .init(instance.ctx.allocator);
    script.force_async = own.force_async;
    own.script = script;
    return script;
}

/// The same for a reader: null too while it has none, which is what a new one says beside its force async (`forcesAsync`).
fn madeState(instance: *const runtime.Instance) ?*script_element_state.State {
    return (Own.get(instance) orelse return null).script;
}

/// The element's force async, which is true at first.
fn forcesAsync(instance: *const runtime.Instance) bool {
    const own = Own.get(instance) orelse return true;
    return if (own.script) |script| script.force_async else own.force_async;
}

/// "Set the element's force async to false".
fn clearForceAsync(instance: *runtime.Instance) void {
    const own = ownOf(instance) orelse return;
    if (own.script) |script| script.force_async = false else own.force_async = false;
}

fn isHtmlScript(instance: *const runtime.Instance) bool {
    return instance.stateAs(State) != null;
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Its states left at its Browser's end (Browser.deinit).
    @import("dom").teardown_sweeps.install(.script_elements, &sweepRemaining);
    // html's script processing model reaches its state.
    script_element_state.install(.{ .state = &getInternal });
    @import("html").script_execution.installFetchHooks();
    // And a connected one whose src is set prepares itself again.
    dom_module.attribute_change_steps.install("script", InternalState.node_steps.attribute_changed.?);
    // The parsers set its parser document, force async and already started.
    dom_module.script_elements.install(.{
        .mark_parser_inserted = &markParserInsertedStep,
        .mark_already_started = &markAlreadyStartedStep,
        .clear_force_async = &clearForceAsyncStep,
        .set_intended_document = &setIntendedDocumentStep,
        .clear_parser_document = &clearParserDocumentStep,
        .script_text = &scriptTextStep,
        .delays_load_event = &scriptsDelayLoadEvent,
    });
}

/// HTML script processing model: a true delaying flag delays the
/// preparation-time document, even after the element is moved or removed.
fn scriptsDelayLoadEvent(document: *runtime.Instance) bool {
    const generation = runtime.SlabAllocator.generationOf(document);
    // The document's Browser's script elements.
    var entries = Registry.iterator(runtime.BrowserScope.ofInstance(document)) orelse return false;
    while (entries.next()) |entry| {
        const internal = entry.internal;
        if (internal.delaying_the_load_event and internal.preparation_time_document == document and
            internal.preparation_time_document_generation == generation) return true;
    }
    return false;
}

/// dom.script_elements: the element's script text (Trusted Types 4.1.2.1).
fn scriptTextStep(element: *runtime.Instance) ?*dom_module.script_elements.ScriptText {
    const internal = getInternal(element) orelse return null;
    return &internal.script_text;
}

/// HTMLScriptElement's own construction steps: the generated chain runs HTMLElement's first.
pub fn initOwn(instance: *runtime.Instance, allocator: std.mem.Allocator, comptime StateType: type, args: anytype) !void {
    _ = allocator;
    _ = StateType;
    _ = args;
    // Set node type to ELEMENT_NODE (already set by Element.init)
    // Set local name to "script"
    try dom_module.node_creation.setNodeLocalName(instance, runtime.DOMString.initInterned("script"));
}

/// HTMLScriptElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (endState(instance)) return;
    // Erase borrowed membership before this element's identity can end.
    dom_module.document_rendering.unblock(instance);
    script_element_state.forgetQueueMembership(instance);
    const own = Own.get(instance).?;
    own.script.?.deinit();
    own.script = null;
    // The registry owns the block, so this returns it to the arena.
    Registry.remove(instance);
    Own.remove(instance);
}

/// The end of a state that no document knows of (dom.plain_teardown.Level.ended_by). False, and nothing done, for one with the processing
/// model's: a document's lists of scripts or its render-blocking set may name the element.
fn endState(instance: *runtime.Instance) bool {
    const own = Own.get(instance) orelse return true;
    if (own.script != null) return false;
    Own.remove(instance);
    return true;
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

// =============================================================================
// Script element state, as this impl's own steps read it
// =============================================================================

/// Whether the script is parser-inserted: its parser document is not null.
fn isParserInserted(instance: *runtime.Instance) bool {
    const internal = madeState(instance) orelse return false;
    return internal.parser_document != null;
}

/// The script's already started flag.
fn hasAlreadyStarted(instance: *runtime.Instance) bool {
    const internal = madeState(instance) orelse return false;
    return internal.already_started;
}

// =============================================================================
// Content Attribute Reflection Helpers
// Spec: https://html.spec.whatwg.org/multipage/dom.html#reflecting-content-attributes-in-idl-attributes
// =============================================================================

// The element's attributes, read in place (dom.element_data, which Element
// installs) and written through Element's own algorithms
// (dom.element_attributes), where "handle attribute changes" runs.
const element_data = @import("dom").element_data;
const element_attributes = @import("dom").element_attributes;

/// Set content attribute `name` - DOM "set an attribute value", the setter
/// steps of a reflected attribute - so the change is observed like any other.
fn setContentAttribute(instance: *runtime.Instance, name: []const u8, value: runtime.DOMString) !void {
    try element_attributes.set(instance, name, value.asSlice(), .{});
}

/// Check if a boolean content attribute exists (presence = true)
fn hasBooleanAttribute(instance: *runtime.Instance, name: []const u8) bool {
    const data = element_data.of(instance) orelse return false;
    return element_data.hasAttribute(data, name);
}

/// Set or remove a boolean attribute (presence = true, absence = false)
fn setBooleanAttribute(instance: *runtime.Instance, name: []const u8, value: bool) !void {
    if (value) {
        // Set the attribute with empty value (presence means true)
        try setContentAttribute(instance, name, runtime.DOMString.initEmpty());
    } else {
        // HTML 2.6.1 "delete the content attribute": DOM "remove an attribute
        // by namespace and local name" given null and `name`.
        element_attributes.remove(instance, null, name);
    }
}

// =============================================================================
// IDL Attribute Implementations - Content Attribute Reflection
// =============================================================================

/// Getter for src
/// HTML 2.6.1 URL getter. The Trusted Types binding override calls this
/// accessor directly rather than emitting a ReflectURL fallback.
pub fn get_src(instance: *runtime.Instance) anyerror!runtime.USVString {
    return dom_module.reflection.get(runtime.USVString, instance, src_reflection);
}

const src_reflection: dom_module.reflection.Spec = .{ .name = "src", .url = true };

/// `src`, a direct member (codegen direct_members.zig), as a [ReflectURL] attribute is.
pub const direct_src = dom_module.reflection.Direct(runtime.USVString, src_reflection).read;

/// Getter for async
/// Spec: [CEReactions] attribute boolean async;
/// Special behavior: returns the "force async" flag OR the async attribute.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-async
pub fn get_async(instance: *runtime.Instance) anyerror!bool {
    // Per spec: The async IDL attribute controls whether the element will execute
    // asynchronously or not. If the element's "force async" flag is set, then,
    // on getting, the async IDL attribute must return true, and on setting,
    // the "force async" flag must first be unset...
    if (forcesAsync(instance)) return true;
    return hasBooleanAttribute(instance, "async");
}

/// Getter for crossOrigin
/// Spec: [CEReactions] attribute DOMString? crossOrigin;
/// Reflects the crossorigin content attribute (limited to known values).
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return dom_module.reflection.getEnumerated(?runtime.DOMString, instance, .{
        .name = "crossorigin",
        .keywords = &.{ "anonymous", "use-credentials" },
        .missing = null,
        .invalid = "anonymous",
    });
}

/// Getter for referrerPolicy
/// Spec: [CEReactions] attribute DOMString referrerPolicy;
/// Reflects the referrerpolicy content attribute.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom_module.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "referrerpolicy",
        .keywords = dom_module.reflection.referrer_policy_keywords,
    });
}

/// Getter for fetchPriority
/// Spec: [CEReactions] attribute DOMString fetchPriority;
/// Reflects the fetchpriority content attribute.
pub fn get_fetchPriority(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom_module.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "fetchpriority",
        .keywords = &.{ "high", "low", "auto" },
        .missing = "auto",
        .invalid = "auto",
    });
}

/// Getter for text
/// Spec: [CEReactions] attribute DOMString text;
/// Returns the child text content (concatenation of all Text node descendants).
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-text
pub fn get_text(instance: *runtime.Instance) anyerror!runtime.DOMString {
    // "On getting, it must return this element's child text content": the
    // data of its Text children, in tree order - not its descendants', and
    // not the source it was last prepared with, which the children may have
    // changed since (script-text.html's "Getter").
    //
    // Spec: https://dom.spec.whatwg.org/#concept-child-text-content
    // The binding frees the returned string with the context's allocator.
    const allocator = instance.ctx.allocator;
    var result = std.ArrayListUnmanaged(u8).empty;
    errdefer result.deinit(allocator);

    var child = interfaces.Node.get_firstChild(instance) catch null;
    while (child) |c| : (child = interfaces.Node.get_nextSibling(c) catch null) {
        const node_type = interfaces.Node.get_nodeType(c) catch continue;
        // A CDATASection is a Text node.
        if (node_type != interfaces.Node.get_TEXT_NODE() and node_type != interfaces.Node.get_CDATA_SECTION_NODE()) continue;
        var data = try interfaces.CharacterData.get_data(c);
        defer data.deinit(allocator);
        try result.appendSlice(allocator, data.asSlice());
    }

    if (result.items.len == 0) return runtime.DOMString.initEmpty();
    return runtime.DOMString.initOwned(try result.toOwnedSlice(allocator));
}

/// Setter for type
/// Spec: [CEReactions, Reflect] attribute DOMString type;
pub fn set_type(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "type", value);
}

/// Setter for src - Trusted Types 4.1.2.5:
/// [CEReactions] attribute (TrustedScriptURL or USVString) src;
pub fn set_src(instance: *runtime.Instance, value: typedefs.TrustedScriptURLOrUSVString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. "Let value be the result of calling get trusted type compliant
    // string with TrustedScriptURL, this's relevant global object, the given
    // value, HTMLScriptElement src, and script."
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script_url, instance, value, "HTMLScriptElement src");
    defer allocator.free(compliant);
    // 2. "Set this's src content attribute to value."
    try setContentAttribute(instance, "src", runtime.DOMString.initInterned(compliant));
}

/// Setter for noModule
/// Spec: [CEReactions, Reflect] attribute boolean noModule;
pub fn set_noModule(instance: *runtime.Instance, value: bool) anyerror!void {
    try setBooleanAttribute(instance, "nomodule", value);
}

/// Setter for async
/// Spec: [CEReactions] attribute boolean async;
/// Special behavior: first unsets the "force async" flag.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-async
pub fn set_async(instance: *runtime.Instance, value: bool) anyerror!void {
    // Per spec: On setting, the "force async" flag must first be unset...
    clearForceAsync(instance);
    try setBooleanAttribute(instance, "async", value);
}

/// Setter for defer
/// Spec: [CEReactions, Reflect] attribute boolean defer;
pub fn set_defer(instance: *runtime.Instance, value: bool) anyerror!void {
    try setBooleanAttribute(instance, "defer", value);
}

/// Setter for crossOrigin
/// Spec: [CEReactions] attribute DOMString? crossOrigin;
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |v| {
        try setContentAttribute(instance, "crossorigin", v);
    } else {
        // Setting to null removes the attribute
        element_attributes.remove(instance, null, "crossorigin");
    }
}

/// Setter for referrerPolicy
/// Spec: [CEReactions] attribute DOMString referrerPolicy;
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "referrerpolicy", value);
}

/// Setter for integrity
/// Spec: [CEReactions, Reflect] attribute DOMString integrity;
pub fn set_integrity(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "integrity", value);
}

/// Setter for fetchPriority
/// Spec: [CEReactions] attribute DOMString fetchPriority;
pub fn set_fetchPriority(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "fetchpriority", value);
}

/// Setter for text - Trusted Types 4.1.2.4:
/// [CEReactions] attribute (TrustedScript or DOMString) text;
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-text
pub fn set_text(instance: *runtime.Instance, value: typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. "Let value be the result of calling get trusted type compliant
    // string with TrustedScript, this's relevant global object, the given
    // value, HTMLScriptElement text, and script."
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, value, "HTMLScriptElement text");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to the given value" - before the
    // children change, whose steps may prepare the script.
    try setScriptText(instance, compliant);
    // 3. "String replace all with the given value within this."
    //
    // Caching alone is not enough. "Prepare the script element" step 5 takes
    // its source from the element's CHILD TEXT CONTENT, and step 6 returns
    // early when that is empty and there is no src - so `s.text = "..."`
    // followed by an insert produced a script the preparation algorithm
    // considered blank and refused to run. "String replace all" is what puts a
    // Text child there, and `Node.set_textContent` is that algorithm.
    try interfaces.Node.set_textContent(instance, runtime.DOMString.initInterned(compliant));

    // Still cached, because `get_text` reads the cache and `runClassicScript`
    // takes its source from it rather than re-walking the children.
    if (getInternal(instance)) |internal| try internal.cacheSourceText(compliant);
}

/// Trusted Types 4.1.2.1: set the script text slot to a copy of `text`.
fn setScriptText(instance: *runtime.Instance, text: []const u8) !void {
    const internal = getInternal(instance) orelse return;
    try internal.script_text.set(instance.ctx.allocator, text);
}

/// Getter for innerText - Trusted Types 4.1.2.2: "Return the result of
/// running get the text steps with this" - HTMLElement's.
pub fn get_innerText(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return interfaces.HTMLElement.get_innerText(instance);
}

/// Setter for innerText - Trusted Types 4.1.2.2:
/// [CEReactions] attribute (TrustedScript or [LegacyNullToEmptyString] DOMString) innerText;
pub fn set_innerText(instance: *runtime.Instance, value: typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // 1. Get trusted type compliant string with TrustedScript, this's
    // relevant global object, the given value, "HTMLScriptElement
    // innerText", and "script".
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, value, "HTMLScriptElement innerText");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to value."
    try setScriptText(instance, compliant);
    // 3. "Run set the inner text steps with this and value" - HTMLElement's.
    try interfaces.HTMLElement.set_innerText(instance, runtime.DOMString.initInterned(compliant));
}

/// Getter for textContent - Trusted Types 4.1.2.3: "Return the result of
/// running get text content with this" - Node's.
pub fn get_textContent(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    return interfaces.Node.get_textContent(instance);
}

/// Setter for textContent - Trusted Types 4.1.2.3:
/// [CEReactions] attribute (TrustedScript or DOMString)? textContent;
pub fn set_textContent(instance: *runtime.Instance, value: ?typedefs.TrustedScriptOrDOMString) anyerror!void {
    const allocator = instance.ctx.allocator;
    // "If the given value is null, act as if it was the empty string."
    const given: typedefs.TrustedScriptOrDOMString = value orelse .{ .domstring = runtime.DOMString.initEmpty() };
    // 1. Get trusted type compliant string with TrustedScript, this's
    // relevant global object, the given value, "HTMLScriptElement
    // textContent", and "script".
    const compliant = try dom_module.trusted_types.compliantStringFor(allocator, .script, instance, given, "HTMLScriptElement textContent");
    defer allocator.free(compliant);
    // 2. "Set this's script text value to value."
    try setScriptText(instance, compliant);
    // 3. "Run set text content with this and value" - Node's.
    try interfaces.Node.set_textContent(instance, runtime.DOMString.initInterned(compliant));
}

/// Setter for charset (obsolete)
/// Spec: [CEReactions, Reflect] attribute DOMString charset;
pub fn set_charset(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "charset", value);
}

/// Setter for event (obsolete)
/// Spec: [CEReactions, Reflect] attribute DOMString event;
pub fn set_event(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "event", value);
}

/// Setter for htmlFor (obsolete)
/// Spec: [CEReactions, Reflect=for] attribute DOMString htmlFor;
pub fn set_htmlFor(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try setContentAttribute(instance, "for", value);
}

/// Operation: supports (static method)
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-script-supports
///
/// The static supports(type) method steps are:
/// 1. If type is "classic", then return true.
/// 2. If type is "module", then return true.
/// 3. If type is "importmap", then return true.
/// 4. If type is "speculationrules", then return true.
/// 5. Return false.
///
/// Note: The type argument has to exactly match these values; we do not perform
/// an ASCII case-insensitive match.
pub fn call_static_supports(instance: *runtime.Instance, @"type": runtime.DOMString) anyerror!bool {
    _ = instance; // Static method - instance not used

    const type_str = @"type".asSlice();

    // Step 1: If type is "classic", return true
    if (std.mem.eql(u8, type_str, "classic")) {
        return true;
    }

    // Step 2: If type is "module", return true
    if (std.mem.eql(u8, type_str, "module")) {
        return true;
    }

    // Step 3: If type is "importmap", return true
    if (std.mem.eql(u8, type_str, "importmap")) {
        return true;
    }

    // Step 4: If type is "speculationrules", return true
    if (std.mem.eql(u8, type_str, "speculationrules")) {
        return true;
    }

    // Step 5: Return false
    return false;
}

// =============================================================================
// Script Preparation and Execution Algorithms
// HTML Standard §4.12.1.1
// =============================================================================

// =============================================================================
// Post-connection steps
// =============================================================================

/// HTML 3.1.6: becoming browsing-context disconnected unblocks rendering.
/// The DOM invokes this for every shadow-including descendant, after clearing
/// connectedness and before adoption changes the node document.
fn scriptRemovingStepsCallback(node: *NodeBase, _: ?*NodeBase) bool {
    // The remove algorithm invokes these steps after detaching the subtree.
    // A cached flag must not suppress cleanup for a shadow-tree descendant.
    // State-preserving moves invoke moving steps instead of this callback.
    if (node.node_type != 1) return false;
    const instance_ptr = instance_bridge.getInstance(node) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    if (!isHtmlScript(instance)) return false;
    if (madeState(instance) != null) dom_module.document_rendering.unblock(instance);
    return true;
}

/// The script element's HTML element post-connection steps.
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
/// Step 1 returns for a parser-inserted script. Step 2 prepares the element.
/// This phase follows the parent's children changed steps and the whole
/// insertion batch, as WebKit ScriptElement::postConnectionSteps does:
/// https://github.com/WebKit/WebKit/blob/main/Source/WebCore/dom/ScriptElement.cpp
///
/// The parser is excluded exactly as the spec excludes it: both tree-building
/// paths set the parser document on the element *before* appending it
/// (`dom_tree_adapter.createElementNode` and `HTMLParser.createDomNodeFromTreeNode`),
/// so `isParserInserted` is already true by the time this runs for them. That
/// matters: the parser appends the script element while it is still empty,
/// then prepares it at the end tag after adding its text children.
fn scriptPostConnectionStepsCallback(node: *NodeBase) bool {
    // ELEMENT_NODE only.
    if (node.node_type != 1) return false;
    if (!std.ascii.eqlIgnoreCase(node.nodeName(), "script")) return false;

    // HTML element post-connection steps run only while the element is still
    // connected. An earlier script in the atomically inserted batch may have
    // removed this one before its turn.
    if (!node.is_connected) return false;

    const instance_ptr = instance_bridge.getInstance(node) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    // Only an HTML script element: an SVG script's steps are
    // SVGScriptElement's.
    if (!isHtmlScript(instance)) return false;

    // Prepare step 1 short-circuits on already started, and the parser owns its
    // own elements. Checking both here keeps a re-insertion from paying for a
    // full prepare that would return immediately anyway.
    if (hasAlreadyStarted(instance)) return false;
    if (isParserInserted(instance)) return false;

    const allocator = instance.ctx.allocator;
    _ = prepareScriptElement(allocator, instance) catch |err| {
        // A script that fails to prepare is not a document that fails to load.
        log.debug("post-connection steps: prepare failed: {}", .{err});
    };
    return true;
}

/// The script element's children changed steps.
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
/// "script children changed steps given changedNode are:
///  1. If the script element is not connected, then return.
///  2. Run the script HTML element post-connection steps, given changedNode."
/// and those steps are "1. If insertedNode is parser-inserted, then return.
/// 2. Prepare the script element given insertedNode."
///
/// This is how a script that was connected while EMPTY - so preparing it
/// returned at step 6 without setting already started - runs once text is put
/// in it: `s.append("code")`, `s.textContent = "code"`, or a Text child's data
/// changing (DOM "replace data" runs the parent's children changed steps).
fn scriptChildrenChangedCallback(parent: *NodeBase, change: dom_module.mutation.ChildrenChange) bool {
    // Golden rule 2: all three browsers skip pure child removal. DOM
    // issues 808/1261 and HTML 10188/4354 track this difference from the
    // current text; insertion and CharacterData replacement still prepare.
    // A child moved in or out by DOM "move" prepares nothing either: the
    // move runs no children changed steps in the standard, and the two
    // shipping browsers that notify on a move skip the script for it -
    // Blink's HTMLScriptElement::ChildrenChanged does not call the loader
    // while Document::StatePreservingAtomicMoveInProgress, Gecko's
    // ScriptElement::ContentInserted returns when aInfo.mOldParent is set
    // (dom/nodes/moveBefore/script-move-before.html).
    if (change == .removed or change == .moved) return false;
    if (parent.node_type != 1) return false;
    if (!std.ascii.eqlIgnoreCase(parent.nodeName(), "script")) return false;
    // Step 1.
    if (!parent.is_connected) return false;

    const instance_ptr = instance_bridge.getInstance(parent) orelse return false;
    const instance: *runtime.Instance = @ptrCast(@alignCast(instance_ptr));
    // Only an HTML script element: an SVG script's steps are
    // SVGScriptElement's.
    if (!isHtmlScript(instance)) return false;

    // Prepare step 1 returns for an already-started script; checking it here
    // keeps every text edit of a script that has run from paying for a call.
    if (hasAlreadyStarted(instance)) return false;
    // Post-connection step 1.
    if (isParserInserted(instance)) return false;

    _ = prepareScriptElement(instance.ctx.allocator, instance) catch |err| {
        log.debug("children changed steps: prepare failed: {}", .{err});
    };
    return true;
}

/// HTML § 4.12.1.1: "The cloning steps for script elements given node, copy,
/// and subtree are to set copy's already started to node's already started."
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
///
/// Without them a clone of a script that has run is a script that has not, and
/// inserting it runs the source again: `document.cloneNode(true)` from a page's
/// own script re-ran that script, which cloned the document again, forever.
fn cloningSteps(node: *runtime.Instance, copy: *runtime.Instance, subtree: bool) anyerror!bool {
    _ = subtree;
    // A script's alone (its kind's own step; the Debug audit calls it for every other
    // node and requires false).
    if (!isHtmlScript(node)) return false;
    // A copy has not started: nothing to say to it of one that has not.
    if (hasAlreadyStarted(node)) (getInternal(copy) orelse return error.OutOfMemory).already_started = true;
    return true;
}

/// dom.script_elements: "Set the element's parser document to the Document"
/// and - the parser's script target document being null or its Document -
/// "set the element's intended document to" it, "and set the element's
/// force async to false" ("in head", a script start tag, steps 2-4).
fn markParserInsertedStep(element: *runtime.Instance, parser_document: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    internal.parser_document = parser_document;
    internal.intended_document = parser_document;
    internal.intended_document_generation = runtime.SlabAllocator.generationOf(parser_document);
    internal.force_async = false;
}

/// dom.script_elements: the element's parser document - and intended
/// document - set to null when it is `document`, a Document going before
/// the element (a streaming parser's private one).
fn clearParserDocumentStep(element: *runtime.Instance, document: *runtime.Instance) void {
    const internal = madeState(element) orelse return;
    if (internal.parser_document == document) internal.parser_document = null;
    if (internal.intended_document == document) internal.intended_document = null;
}

/// dom.script_elements: "set the element's intended document to the
/// parser's script target document" (step 3, a streaming parser that runs
/// scripts).
fn setIntendedDocumentStep(element: *runtime.Instance, document: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    internal.intended_document = document;
    internal.intended_document_generation = runtime.SlabAllocator.generationOf(document);
}

/// dom.script_elements: "set the element's force async to false", with no
/// parser document (the fragment parser's Fragment scripting mode).
fn clearForceAsyncStep(element: *runtime.Instance) void {
    if (isHtmlScript(element)) clearForceAsync(element);
}

/// dom.script_elements: "set the script element's already started to true"
/// (the HTML fragment parsing algorithm's scripts).
fn markAlreadyStartedStep(element: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    internal.already_started = true;
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { blocking, async, src };

/// Whether a change of `name` is the element's own affair (dom.attribute_change_steps TypeSteps.quiet): a source that comes prepares no script
/// that is in no document, and what has no state blocks no rendering.
fn changesQuietly(instance: *runtime.Instance, name: Stepped) bool {
    return switch (name) {
        .async => true,
        .src => !(instance_bridge.getNodeBase(instance) orelse return false).is_connected,
        .blocking => madeState(instance) == null,
    };
}

/// The attribute change steps HTML defines for script elements, and the
/// force-async rule that rides on the same event.
///
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#script-processing-model
/// "1. If namespace is not null, then return.
///  2. If localName is src and element is connected, then run the script HTML
///     element post-connection steps, given element."
/// "When an async attribute is added to a script element el, the user agent
///  must set el's force async to false."
///
/// Only when src is SET: removing it prepares nothing. The spec text reads
/// "src" with no condition on the value, but the review of whatwg/html PR
/// 10188 that wrote these steps settled on "set or changed", which is what
/// browsers do and what remove-src-attr-prepare-a-script.html asserts:
/// preparing on a removal would run a connected, unstarted script's inline
/// text.
///
/// A script inserted with an invalid type, or with no src and no text, is
/// connected and not yet started; setting its src afterwards is what runs it
/// (change-src-attr-prepare-a-script.html, execution-timing/023.html).
fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    // Installed for the local name "script", which an SVG script shares; the
    // steps are the HTML script element's.
    if (!isHtmlScript(element)) return;

    // Step 1, "If namespace is not null, then return": the names of `Stepped` are in none.

    // HTML 3.1.6: changing blocking so the element is no longer potentially
    // render-blocking removes it. Adding a token never retroactively blocks.
    // An implicit parser classic blocker keeps blocking after token removal.
    if (name == .blocking and
        !@import("html").script_execution.isPotentiallyRenderBlocking(element))
    {
        dom_module.document_rendering.unblock(element);
    }

    if (name == .async and old_value == null and value != null) {
        clearForceAsync(element);
    }

    // Step 2, for a src that is set.
    if (name != .src or value == null) return;
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    // The post-connection steps: step 1 returns for a parser-inserted script,
    // and prepare step 1 for one that has started.
    if (isParserInserted(element)) return;
    if (hasAlreadyStarted(element)) return;
    _ = prepareScriptElement(element.ctx.allocator, element) catch |err| {
        log.debug("attribute change steps: prepare failed: {}", .{err});
    };
}

/// Prepare the script element
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#prepare-the-script-element
///
/// This is the main entry point for script preparation. It determines the script type,
/// validates preconditions, and either immediately executes (for inline classic scripts)
/// or queues the script for later execution.
///
/// Returns true if the script was prepared successfully and may need execution,
/// false if preparation was aborted.
pub fn prepareScriptElement(
    allocator: std.mem.Allocator,
    script_element: *runtime.Instance,
) ScriptExecutionError!bool {
    // Import the script_execution module from html module
    const html = @import("html");
    return html.script_execution.prepareScriptElement(allocator, script_element);
}

/// Execute the script element
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#execute-the-script-element
///
/// Executes the prepared script using V8.
pub fn executeScriptElement(
    allocator: std.mem.Allocator,
    script_element: *runtime.Instance,
) ScriptExecutionError!void {
    // Import the script_execution module from html module
    const html = @import("html");
    return html.script_execution.executeScriptElement(allocator, script_element);
}

/// Script execution error type
pub const ScriptExecutionError = error{
    InvalidScriptElement,
    ScriptingDisabled,
    DocumentMismatch,
    ParseError,
    NetworkError,
    SecurityError,
    AlreadyStarted,
    NotConnected,
    OutOfMemory,
};

/// dom.teardown_sweeps: at its Browser's end, every HTMLScriptElement state still in
/// `scope`'s table - an orphan's no teardown reached - frees what it owns.
fn sweepRemaining(scope: *runtime.BrowserScope) void {
    if (Registry.iterator(scope)) |first| {
        // No element names a state that is gone.
        var entries = first;
        while (entries.next()) |entry| Own.remove(@ptrCast(@alignCast(entry.instance)));
    }
    Registry.deinitAllAndClear(scope);
}
