//! Implementation for HTMLLabelElement interface
//!
//! Spec: HTML § 4.10.4 The label element
//! https://html.spec.whatwg.org/multipage/forms.html#the-label-element
//!
//! htmlFor reflects `for` (the generated interface's). Here: the labeled
//! control, the label's form, and its activation behaviour. The spec leaves
//! that behaviour to the platform, except that "the activation behavior of a
//! label element for events targeted at interactive content descendants of a
//! label element, and any descendants of those interactive content
//! descendants, must be to do nothing". Every browser's platform behaviour
//! is to click the labeled control (Blink's HTMLLabelElement::
//! DefaultEventHandler dispatches a simulated click at it), and so does this
//! one.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const form_associated = @import("html").form_associated;
const dom = @import("dom");
const HTMLLabelElement = interfaces.HTMLLabelElement;

pub const State = HTMLLabelElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// HTMLLabelElement keeps nothing beyond its attributes.
pub const InternalState = struct {
    /// Nothing to end (dom.plain_teardown).
    pub const plain_teardown: @import("dom").plain_teardown.Level = .nothing;
};

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Installed before any label exists (idempotent).
    dom.activation.install(.{ .only_of = &interfaces.HTMLLabelElement.vtable, .has = &hasActivationBehavior, .run = &runActivationBehavior });
}

/// Deinitialize instance
pub fn deinit(instance: *runtime.Instance) void {
    interfaces.HTMLElement.deinit(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

/// Getter for form: "1. If the label element has no labeled control, then
/// return null. 2. If the label element's labeled control is not a
/// form-associated element, then return null. 3. Return the label element's
/// labeled control's form owner (which can still be null)."
pub fn get_form(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    const control = form_associated.labeledControl(instance) orelse return null;
    // Every labelable element but a form-associated custom element (not
    // implemented) is a form-associated element.
    return form_associated.formOwner(control);
}

/// Getter for control: "the label element's labeled control, if any, or
/// null if there isn't one."
pub fn get_control(instance: *runtime.Instance) anyerror!?*runtime.Instance {
    return form_associated.labeledControl(instance);
}

// ============================================================================
// Activation behaviour
// ============================================================================

fn hasActivationBehavior(target: *runtime.Instance) bool {
    return target.stateAs(State) != null;
}

/// Whether `node` is interactive content: a (with href), audio and video
/// (with controls), button, details, embed, iframe, img (with usemap),
/// input (not hidden), label, select and textarea.
fn isInteractiveContent(node: *runtime.Instance) bool {
    if (!form_associated.isElement(node)) return false;
    if (form_associated.isElementNamed(node, "a")) return form_associated.hasAttribute(node, "href");
    if (form_associated.isElementNamed(node, "audio") or form_associated.isElementNamed(node, "video")) return form_associated.hasAttribute(node, "controls");
    if (form_associated.isElementNamed(node, "img")) return form_associated.hasAttribute(node, "usemap");
    if (form_associated.isInput(node)) {
        var buffer: [16]u8 = undefined;
        return !std.mem.eql(u8, form_associated.inputType(node, &buffer), "hidden");
    }
    const names = [_][]const u8{ "button", "details", "embed", "iframe", "label", "select", "textarea" };
    var local = interfaces.Element.get_localName(node) catch return false;
    defer local.deinit(node.ctx.allocator);
    for (names) |name| {
        if (std.ascii.eqlIgnoreCase(local.asSlice(), name)) return true;
    }
    return false;
}

/// The label's activation behaviour, given the click event: nothing for an
/// event targeted at an interactive content descendant or anything inside
/// one; otherwise the focus and then a click for the labeled control, of the
/// user's where the label's is (GitHub #998).
fn runActivationBehavior(label: *runtime.Instance, event: *runtime.Instance, dispatched_at: *runtime.Instance) bool {
    // The node the click was dispatched at (dom.activation.Behavior.run), not
    // the event's target, which is a shadow host once the dispatch of a click
    // inside a shadow tree is over. From it to the label in the flat tree,
    // the way the event came: interactive content means that the click was
    // that content's, not the label's, a slotted button's too - as Blink's
    // HTMLLabelElement::IsInInteractiveContent, over the event's path, and
    // Gecko's nsContentUtils::IsInInteractiveHTMLContent.
    var node: ?*runtime.Instance = dispatched_at;
    while (node) |n| : (node = form_associated.flatParentOf(n)) {
        if (n == label) break;
        // (That ends it: a button in a label in a link does not follow the link, WPT dom/events/Event-dispatch-single-activation-behavior.html. So it is in Firefox, and Chrome follows.)
        if (isInteractiveContent(n)) return true;
    }
    // (Without one that a click does anything to, it is for what is around the label: a button whose text is in one, WPT html/semantics/popovers/label-in-invoker.html.)
    const control = form_associated.labeledControl(label) orelse return false;
    if (form_associated.isDisabled(control)) return false;
    // A click the control's own subtree received is the control's.
    var inside: ?*runtime.Instance = dispatched_at;
    while (inside) |n| : (inside = form_associated.flatParentOf(n)) {
        if (n == control) return false;
    }
    // HTML 4.10.4 leaves activation to platform behavior. Blink's
    // HTMLLabelElement::DefaultEventHandlerInternal and current Gecko's
    // HTMLLabelElement::PostHandleEvent focus before clicking; WebKit
    // clicks first. Blink/WebKit have no modifier filter (Gecko does).
    // The two majority decisions together follow Blink (row72 Q13/Q14).
    const html = @import("html");
    var click: html.user_input.HandedOnClick = .of(event);
    defer click.deinit();
    const control_ref = html.user_input.Weak.of(control);
    // Focusing step 1 resolves a delegating host even though the host is
    // not itself click focusable (HTML 6.6.2). An unfocusable control with
    // no delegate is still a no-op in step 2.
    html.focus.focusInView(control, null, .click);
    // Focus listeners may remove the control, repoint the label and run GC.
    // TODO(refcount step 7): hold a counted reference across both steps,
    // as the engines do; meanwhile click the original only if still live.
    if (control_ref.get()) |live| click.fireAt(live);
    return true;
}
