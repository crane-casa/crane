//! Implementation for the HTMLOrSVGOrMathMLElement mixin (formerly
//! HTMLOrSVGElement; HTML includes it in HTMLElement, SVGElement and
//! MathMLElement): dataset, nonce, autofocus, tabIndex, focus() and blur().
//!
//! Its includers inherit these members by alias (codegen/inherited_mixins.zig):
//! each is implemented here once, with the element as `this`
//! (src/webidl/AGENTS.md "Mixin members are inherited"). autofocus is
//! [Reflect]: the generated mixin module reflects it.
//!
//! The [[CryptographicNonce]] slot (HTML 2.5.6) is every includer's, in its
//! element's sparse rare block (dom.node_rare_data's `nonce` bytes:
//! WebKit's m_nonce, Blink's kNonce), which Element's rare-data teardown
//! frees at both of the element's exits - its deinit and its Browser's
//! teardown sweep. The nonce steps - attribute change, hiding when
//! browsing-context connected, cloning - are installed here once, for the
//! three namespaces.
//!
//! Spec: https://html.spec.whatwg.org/multipage/dom.html#htmlorsvgelement
//! Spec: https://html.spec.whatwg.org/multipage/urls-and-fetching.html#nonce-attributes

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dictionaries = @import("dictionaries");
const webidl = @import("webidl");
const dom = @import("dom");
const HTMLOrSVGOrMathMLElement = interfaces.HTMLOrSVGOrMathMLElement;

pub const State = HTMLOrSVGOrMathMLElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidStateError,
};

/// Internal state for implementation-specific data. None: a mixin has no
/// instances; the nonce slot is its includer's rare data.
pub const InternalState = struct {};

/// The element's sparse rare block (dom.node_rare_data). The block MOVES
/// when a field is added: read it by value (`rare_data.of`), write it
/// through the holder's address (`rare_data.access`), and never keep either
/// across a call that can run script or add a field.
const rare_data = dom.node_rare_data;
const element_data = dom.element_data;

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";
const mathml_namespace = "http://www.w3.org/1998/Math/MathML";

/// The hooks this mixin owns (src/dom), installed once, at process start.
pub fn installHooks() void {
    // HTML 2.5.6's nonce attribute change steps, for "elements that
    // include HTMLOrSVGOrMathMLElement" - every element of the three
    // namespaces.
    inline for (.{ html_namespace, svg_namespace, mathml_namespace }) |namespace| {
        dom.attribute_change_steps.installForAttribute(namespace, "nonce", .{ .change = &nonceAttributeChanged, .read = &nonceValueOf });
    }
    // Hiding, when browsing-context connected: an HTML element's in the
    // post-connection steps, an SVG or MathML element's in the insertion
    // steps (`nonceConnectionSteps`). BEFORE the element's own steps: a
    // script element's own steps prepare and run it - the HTML script's
    // post-connection steps, the SVG script's insertion steps - and the
    // script sees its nonce attribute already hidden, as it did when the
    // global callback lists ran nonce hiding first (crane/cn-nonce-hidden-
    // during-script.html; lane ins653's round-1 A/B caught these running
    // after the script's steps).
    dom.node_steps.registerPostConnection(.{ .run = &nonceConnectionSteps, .filter = .{ .elements = true, .connected = true, .nonce = true }, .phase = .before_kind });
    // All three behind the nonce field of the element's rare data (for cloning, the element's or
    // its copy's: node_steps.runCloning): an element with none has no nonce.
    dom.node_steps.registerInsertion(.{ .run = &nonceInsertionSteps, .filter = .{ .elements = true, .connected = true, .nonce = true }, .phase = .before_kind });
    dom.node_steps.registerCloning(.{ .run = &nonceCloningSteps, .filter = .{ .elements = true, .nonce = true }, .phase = .after_kind });
    // The parser's html/body attribute merge (dom.nonce_hiding).
    dom.nonce_hiding.install(.{ .hide = &hideMergedNonce, .has_nonce = &hasNonceValue });
}

/// Whether `instance` is an element that includes this mixin: an HTML, SVG
/// or MathML element. The binding's brand check guarantees it for script;
/// a native caller can pass any instance.
fn includesMixin(instance: *runtime.Instance) bool {
    return instance.stateAs(interfaces.HTMLElement.State) != null or
        instance.stateAs(interfaces.SVGElement.State) != null or
        instance.stateAs(interfaces.MathMLElement.State) != null;
}

// =============================================================================
// dataset
// =============================================================================

/// Getter for dataset: a DOMStringMap whose element is this one (its
/// construction argument). The generated [SameObject] accessor of each
/// includer keeps it in the element's rare data.
/// Spec: https://html.spec.whatwg.org/multipage/dom.html#dom-dataset
pub fn get_dataset(instance: *runtime.Instance) anyerror!*runtime.Instance {
    return interfaces.DOMStringMap.initWith(instance.ctx.allocator, instance.ctx, .{ .element = instance });
}

// =============================================================================
// nonce: HTML 2.5.6 [[CryptographicNonce]]
// =============================================================================

/// Getter for nonce: the slot's value. Its result is the caller's, valid
/// even after the element changes or is destroyed.
/// Spec: https://html.spec.whatwg.org/multipage/urls-and-fetching.html#dom-noncedelement-nonce
pub fn get_nonce(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return runtime.DOMString.initDupe(instance.ctx.allocator, nonceValueOf(instance));
}

/// Setter for nonce: the slot becomes the value - bytes of their own, the
/// copy made before the old one is freed. An instance that is no includer
/// is rejected before anything is copied.
pub fn set_nonce(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    if (!includesMixin(instance)) return error.InvalidStateError;
    const a = rare_data.access(instance) orelse return error.InvalidStateError;
    try rare_data.putBytes(rare_data.contextOf(instance), a.holder, .nonce, value.asSlice());
}

/// The internal CSP reader (dom.attribute_change_steps.readForAttribute)
/// borrows; the IDL getter copies. "" for no slot, and for an element with
/// no rare data, which has none.
fn nonceValueOf(instance: *runtime.Instance) []const u8 {
    return rare_data.getBytes(rare_data.of(instance), .nonce) orelse "";
}

/// HTML 2.5.6 attribute change steps 1-4. The registry has checked the
/// element namespace and attribute local name; a namespaced attribute does
/// not change [[CryptographicNonce]]. Removal clears it.
fn nonceAttributeChanged(instance: *runtime.Instance, _: []const u8, _: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
    if (namespace != null) return;
    if (!includesMixin(instance)) return;
    if (value) |bytes| {
        set_nonce(instance, runtime.DOMString.initInterned(bytes)) catch {
            // The attribute has already changed. A failed copy must never
            // leave its previous nonce authorizing the new content.
            clearNonce(instance);
        };
    } else {
        clearNonce(instance);
    }
}

/// HTML 2.5.6: "Whenever an element including HTMLOrSVGOrMathMLElement
/// becomes browsing-context connected", hide a nonempty nonce content
/// attribute if any policy was header-delivered. WebKit's
/// Element::hideNonceSlow likewise preserves the slot around the change.
///
/// When: an SVG or MathML element hides in its insertion steps - "becomes
/// browsing-context connected" happens as it is inserted (HTML 2.1.4), so
/// an SVG script, which runs in its own insertion steps after this one
/// (crane/cn-nonce-hidden-during-script.html), already sees the attribute
/// hidden. Deviation for an HTML element, stated: it hides in the
/// post-connection steps (`nonceConnectionSteps`), before an HTML script
/// runs in its own: all three aligned stable browsers pass
/// script-nonces-hidden.html 12/12 (cc74d2669f, 2026-10-06), which needs a
/// custom element's connectedCallback enqueued before the hiding's
/// attributeChangedCallback - and only HTML elements are custom elements.
fn nonceInsertionSteps(node: *dom.NodeBase) bool {
    const instance = nonceCandidate(node) orelse return false;
    if (instance.stateAs(interfaces.HTMLElement.State) != null) return false;
    hideNonce(instance);
    return true;
}

/// The post-connection half of `nonceInsertionSteps`: an HTML element's.
fn nonceConnectionSteps(node: *dom.NodeBase) bool {
    const instance = nonceCandidate(node) orelse return false;
    if (instance.stateAs(interfaces.HTMLElement.State) == null) return false;
    hideNonce(instance);
    return true;
}

/// A connected element with a nonce slot: every connected element with rare
/// data passes here, and one without a slot has no nonce to hide - nothing is
/// made for it. Only includers ever have one (set_nonce).
fn nonceCandidate(node: *dom.NodeBase) ?*runtime.Instance {
    if (node.node_type != 1 or !node.is_connected) return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(dom.instance_bridge.getInstance(node) orelse return null));
    if (rare_data.getBytes(rare_data.of(instance), .nonce) == null) return null;
    return instance;
}

/// dom.nonce_hiding's hide: the parser added a nonce attribute to
/// `instance`, connected (an html or body element it had made already). The
/// attribute's change steps gave it a slot; none means nothing to hide.
fn hideMergedNonce(instance: *runtime.Instance) void {
    if (!includesMixin(instance)) return;
    if (rare_data.getBytes(rare_data.of(instance), .nonce) == null) return;
    hideNonce(instance);
}

/// dom.nonce_hiding's has_nonce: a nonempty [[CryptographicNonce]].
fn hasNonceValue(instance: *runtime.Instance) bool {
    return nonceValueOf(instance).len > 0;
}

/// HTML 2.5.6's hiding steps 1-2.3 for `instance`, connected with a slot.
fn hideNonce(instance: *runtime.Instance) void {
    const data = element_data.of(instance) orelse return;
    const attribute = element_data.getAttributeByNamespaceAndLocalName(data, null, "nonce") orelse return;
    if (attribute.value.len == 0) return;
    const document = (interfaces.Node.get_ownerDocument(instance) catch null) orelse return;
    // Step 2's "CSP list contains a header-delivered Content Security
    // Policy": a list that cannot be read - no policy container, or an
    // unenforceable one - may hold one, and hiding is the closed answer
    // (lane leaks6).
    if (dom.policy_containers.of(document)) |container| {
        if (!container.csp_list.contains_header_policy and !container.csp_list.blocksEverything()) return;
    }
    if ((interfaces.Document.get_defaultView(document) catch null) == null) return;
    // Steps 2.1-2.3: keep the old allocation outside the slot while the
    // attribute-change step clears it, then restore it without copying. The
    // holder is read again after the change: the steps can add fields and
    // move the block (the nonce keeps its bit, so the restore never
    // allocates).
    const a = rare_data.access(instance) orelse return;
    const saved = rare_data.takeBytes(a.holder, .nonce) orelse return;
    defer rare_data.restoreBytes(rare_data.contextOf(instance), a.holder, .nonce, saved);
    dom.element_attributes.set(instance, "nonce", "", .{}) catch {};
}

/// HTML 2.5.6 cloning steps: "set copy's [[CryptographicNonce]] to node's
/// [[CryptographicNonce]]" - an owned copy, not the source buffer. Copying
/// the attributes may have set the copy's slot from the nonce attribute; a
/// node with no slot leaves the copy with none.
fn nonceCloningSteps(node: *runtime.Instance, copy: *runtime.Instance, _: bool) anyerror!bool {
    // An element (the step's filter, dom.node_steps), it or its copy with rare data: a copy whose
    // attributes gave it a slot the source does not have is cleared below.
    const base = dom.instance_bridge.getNodeBase(node) orelse return false;
    if (base.node_type != dom.NodeBase.ELEMENT_NODE) return false;
    if (rare_data.getBytes(rare_data.of(node), .nonce)) |value| {
        try set_nonce(copy, runtime.DOMString.initInterned(value));
    } else if (rare_data.getBytes(rare_data.of(copy), .nonce) != null) {
        clearNonce(copy);
    } else return false;
    return true;
}

/// [[CryptographicNonce]] becomes null; nothing to do for an element with no
/// rare data, which has none.
fn clearNonce(instance: *runtime.Instance) void {
    const a = rare_data.access(instance) orelse return;
    rare_data.clearBytes(rare_data.contextOf(instance), a.holder, .nonce);
}

// =============================================================================
// tabIndex
// =============================================================================

/// Getter for tabIndex. The setter is [ReflectSetter]: the generated mixin
/// module reflects it.
/// Spec: https://html.spec.whatwg.org/multipage/interaction.html#dom-tabindex
pub fn get_tabIndex(instance: *runtime.Instance) anyerror!i32 {
    if (element_data.of(instance) == null) return -1;
    return direct_tabIndex(dom.node_base.ofState(instance.state));
}

/// Whether `name`, one in the HTML namespace, is one of `tags`: names of HTML's own table, each of which has ONE record for every element
/// of that name with no prefix.
inline fn isOneOf(name: *const dom.element_name.ElementName, comptime tags: []const []const u8) bool {
    const table = @import("html_core").tag_name_intern;
    if (table.htmlPlaceOf(name)) |place| return table.HtmlTags(tags).has(place);
    inline for (tags) |tag| if (std.mem.eql(u8, name.local_name, tag)) return true;
    return false;
}

/// `tabIndex`, a direct member (codegen/direct_members.zig).
pub fn direct_tabIndex(element: *const dom.NodeBase) i32 {
    const data = element_data.ofElement(element);
    // Getter steps 1-2: HTML's integer prefix parser, then the IDL long range.
    if (data.indexOfLocal("tabindex")) |index| {
        if (dom.reflection.parseInteger(data.valueAt(index).?)) |parsed| {
            if (parsed >= std.math.minInt(i32) and parsed <= std.math.maxInt(i32)) return @intCast(parsed);
        }
    }
    // Step 3: "If this is an a, area, button, frame, iframe, input, object,
    // select, textarea, or SVG a element, or is a summary element that is a
    // summary for its parent details, then return 0" - and MathML Core
    // 2.1.4 adds the MathML a. Historical defaults depend on the element's
    // name, not its current focusability (disabled and hidden inputs still
    // default to 0). Step 4: return -1.
    const namespace = data.namespaceSlice() orelse return -1;
    const name = data.localName();
    if (data.name.namespace == .html) {
        if (isOneOf(data.name, &.{ "a", "area", "button", "frame", "iframe", "input", "object", "select", "textarea" })) return 0;
        if (isOneOf(data.name, &.{"summary"})) {
            const parent = element.parent_node orelse return -1;
            const parent_data = element_data.ofNode(parent) orelse return -1;
            if (!std.mem.eql(u8, parent_data.namespaceSlice() orelse "", html_namespace) or
                !std.mem.eql(u8, parent_data.localName(), "details")) return -1;
            // A summary for its parent details is its first summary child.
            var child: ?*const dom.NodeBase = parent.firstChild();
            while (child) |node| : (child = node.next_sibling) {
                const child_data = element_data.ofNode(node) orelse continue;
                if (std.mem.eql(u8, child_data.namespaceSlice() orelse "", html_namespace) and
                    std.mem.eql(u8, child_data.localName(), "summary")) return if (node == element) 0 else -1;
            }
        }
    } else if (std.mem.eql(u8, name, "a") and
        (std.mem.eql(u8, namespace, svg_namespace) or std.mem.eql(u8, namespace, mathml_namespace)))
    {
        return 0;
    }
    return -1;
}

// =============================================================================
// focus() and blur()
// =============================================================================

/// Operation: focus: the focusing steps (src/html/focus.zig).
/// Spec: https://html.spec.whatwg.org/multipage/interaction.html#dom-focus
pub fn call_focus(instance: *runtime.Instance, options: webidl.Opt(dictionaries.FocusOptions)) anyerror!void {
    // focusVisible decides whether focus is indicated (:focus-visible) - "does
    // not exist" leaves it to the user agent's heuristic.
    const focus_visible: ?bool = if (options.was_passed) options.value.focusVisible else null;
    const prevent_scroll = if (options.was_passed) options.value.preventScroll orelse false else false;
    @import("html").focus.focusMethod(instance, focus_visible, prevent_scroll);
}

/// Operation: blur: the unfocusing steps (src/html/focus.zig).
/// Spec: https://html.spec.whatwg.org/multipage/interaction.html#dom-blur
pub fn call_blur(instance: *runtime.Instance) anyerror!void {
    @import("html").focus.blurMethod(instance);
}
