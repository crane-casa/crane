//! Implementation for HTMLTemplateElement interface

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const dom = @import("dom");
const HTMLTemplateElement = interfaces.HTMLTemplateElement;

pub const State = HTMLTemplateElement.State;

pub const ImplError = error{
    NotImplemented,
};

/// Internal state for implementation-specific data
/// Implementations can replace this with a real struct containing:
/// - Private data not exposed via WebIDL attributes
/// - Cached computations, buffers, etc.
pub const InternalState = struct {
    /// The template's cloning steps, dispatched by kind (dom.node_steps;
    /// GitHub #653/#676): its contents, which the clone's walk copies.
    pub const node_steps: dom.node_steps.Steps = .{ .cloning_contents = &contentsToClone };

    /// Kept by value in this interface's own State (runtime.OwnState, the
    /// State's `_embedded`; lane perf2 batch 5, Z7): a node is one block.
    pub const embedded_in_state = true;

    /// A template whose contents nobody asked for has none (`establishContents`), and one that has some goes when they have gone
    /// (dom.plain_teardown).
    pub const plain_teardown: dom.plain_teardown.Level = .{ .contents = .{ .pointer = @offsetOf(InternalState, "content"), .generation = @offsetOf(InternalState, "content_generation") } };

    content: ?*runtime.Instance = null,
    content_generation: u64 = 0,
};
const Registry = runtime.OwnState(State, InternalState);

pub fn installHooks() void {
    dom.template_contents.install(.{ .made = &madeContents });
}

/// The contents of `instance`, or null while it has none.
fn madeContents(instance: *runtime.Instance) ?*runtime.Instance {
    return (Registry.get(instance) orelse return null).content;
}

/// The contents of `template`, a template that stands, made where it has none.
inline fn contentsOf(template: *dom.NodeBase) !*dom.NodeBase {
    const state: *State = @ptrFromInt(@intFromPtr(template) - dom.node_base.offset_in_state);
    const internal = Registry.ofState(state) orelse return establishContents(template, state);
    const content = internal.content orelse return establishContents(template, state);
    // Never a fragment freed, or its slot reissued, under the template: the
    // template owns it, so this holds unless that ownership is broken - and
    // then this answers InvalidStateError rather than another object.
    if (runtime.SlabAllocator.generationOf(content) != internal.content_generation) return error.InvalidStateError;
    return dom.node_base.ofState(content.state);
}

/// Make the contents of `template`, whose State is `state` and which has none. HTML 4.12.3 makes them "when a template element is created". Here they are
/// made when they are first asked for: by script, by the parser that has a node for them, or by the clone of a template that
/// has something in its own. Until then nobody can tell: they are empty, and are found through the template alone. Blink and WebKit do the same (HTMLTemplateElement::content in both);
/// Gecko makes them with the element. Most templates that script makes are filled by innerHTML or never looked into, and
/// contents are a second node, in a second document.
noinline fn establishContents(template: *dom.NodeBase, state: *State) !*dom.NodeBase {
    // HTML 4.12.3, establishing template contents, steps 1–3.
    const instance = template.instance();
    const contents = (if (template.documentBase()) |document| dom.prepared_elements.makeContents(document) else null) orelse
        try firstContents((try interfaces.Node.get_ownerDocument(instance)) orelse return error.InvalidStateError);
    const content = contents.instance();
    errdefer dom.node_creation.destroyUninserted(content);
    const internal = if (Registry.ofState(state)) |own| @constCast(own) else Registry.createFor(State, instance);
    try dom.template_contents.setHost(contents, template);
    internal.* = .{ .content = content, .content_generation = runtime.SlabAllocator.generationOf(content) };
    // The fragment is this template's natively: while the template lives,
    // its content is never the collector's to free
    // (dom.template_contents.ownedByLiveTemplate), and deinit below frees it
    // or hands it to its wrapper. The content's WRAPPER - its identity and
    // expandos - and its owner document's live as long as the template's by the
    // collector's walk of the host-including tree (dom.wrapper_tracing), as
    // Blink's HTMLTemplateElement::Trace visits content_. No traced edge: a
    // template script has not seen has no wrapper to hang one from, so the
    // edge waited as a strong hold on the content, which counts in the
    // template's own tree - parsed, untouched and dropped, it held itself
    // until its page ended (lane parse2).
    return contents;
}

/// A fragment in the inert document that `document` has for templates' contents, made by the steps, as that one's first is, and each one
/// where somebody is told of every new node: the others are made as it was (dom.prepared_elements).
noinline fn firstContents(document: *runtime.Instance) !*dom.NodeBase {
    const owner = try dom.template_contents.ownerDocument(document);
    const inert = dom.node_base.ofState(owner.state);
    const born = dom.node_copy.newIn(interfaces.DocumentFragment, inert, .{}) orelse
        return dom.node_base.ofState((try interfaces.Document.call_createDocumentFragment(owner)).state);
    dom.prepared_elements.learnFragment(inert, born);
    return born;
}

/// HTML 4.12.3: "The cloning steps for template elements given node, copy, and subtree are: 1. If subtree is false, then return.
/// 2. For each child of node's template contents's children, in tree order: clone a node given child with document set to copy's
/// template contents's node document, subtree set to true, and parent set to copy's template contents." These are the two
/// fragments step 2 names; the clone's walk does the rest (dom.node_steps.Contents). Null where the source has nothing in its
/// contents: the copy's are made when they are asked for.
fn contentsToClone(node: *dom.NodeBase, copy: *dom.NodeBase) anyerror!?dom.node_steps.Contents {
    const source = dom.node_base.ofLiveNode(madeContents(node.instance()) orelse return null) orelse return error.InvalidStateError;
    if (source.firstChild() == null) return null;
    return .{ .source = source, .copy = try contentsOf(copy) };
}

/// HTMLTemplateElement's own teardown: the generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Registry.get(instance)) |internal| {
        // The template owns its content (establishContents): it goes with
        // the template. Script may still hold the content's wrapper - it can
        // hold `t.content` without `t` - so a wrapped fragment is made
        // nobody's template contents and left to its wrapper, whose
        // collection then frees it; an unwrapped one is freed now. During a
        // coordinated teardown the realm's own sweep frees what is left, and
        // a wrapper cache is never queried then - but a fragment no wrapper
        // can reach any more ([wrap_tracking]: its last wrapper finalized,
        // instance_lifecycle.provablyUnwrapped) has no entry left for that
        // sweep, so it is freed here too, its storage the teardown's (lane
        // pageretention1: a removed frame's templates, whose realm the
        // collector took whole, kept their contents until the Browser ended).
        if (internal.content) |content| {
            if (runtime.SlabAllocator.generationOf(content) == internal.content_generation) {
                if (dom.template_contents.goesWithItsTemplate(instance, content)) {
                    dom.template_contents.goesWithHost(content);
                    dom.node_creation.destroyUninserted(content);
                } else dom.template_contents.releaseHost(content);
            }
            internal.content = null;
        }
    }
    Registry.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
    // TODO: Implement constructor logic with parameters
}

/// Getter for content, which makes them where nobody asked before (`establishContents`)
pub fn get_content(instance: *runtime.Instance) anyerror!*runtime.Instance {
    if (instance.stateAs(State) == null) return error.InvalidStateError;
    return (try contentsOf(dom.node_base.ofLiveNode(instance) orelse return error.InvalidStateError)).instance();
}

/// `content`, a direct member (codegen direct_members.zig).
pub fn direct_content(template: *const dom.NodeBase) error{AskGeneric}!?*const dom.NodeBase {
    return contentsOf(@constCast(template)) catch error.AskGeneric;
}

/// Getter for shadowRootMode: "The shadowRootMode IDL attribute must reflect
/// the shadowrootmode content attribute, limited to only known values."
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-template-shadowrootmode
///
/// The shadowrootmode attribute is enumerated: "open" and "closed" (ASCII
/// case-insensitively); its missing and invalid value defaults are the None
/// state, which has no keyword, so reflection answers the empty string.
pub fn get_shadowRootMode(instance: *runtime.Instance) anyerror!runtime.DOMString {
    var value = (try interfaces.Element.call_getAttributeNS(instance, null, runtime.DOMString.initInterned("shadowrootmode"))) orelse return runtime.DOMString.initEmpty();
    defer value.deinit(instance.ctx.allocator);
    if (std.ascii.eqlIgnoreCase(value.asSlice(), "open")) return runtime.DOMString.initInterned("open");
    if (std.ascii.eqlIgnoreCase(value.asSlice(), "closed")) return runtime.DOMString.initInterned("closed");
    return runtime.DOMString.initEmpty();
}

/// Setter for shadowRootMode: reflection's setter steps set the content
/// attribute to the given value.
pub fn set_shadowRootMode(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttributeNS(instance, null, runtime.DOMString.initInterned("shadowrootmode"), .{ .domstring = value });
}

/// Getter for shadowRootSlotAssignment: HTML 4.12.3 - the IDL attribute
/// reflects the shadowrootslotassignment content attribute, limited to only
/// known values ("named", "manual"); its missing and invalid value defaults
/// are both Named.
/// Spec: https://html.spec.whatwg.org/multipage/scripting.html#dom-template-shadowrootslotassignment
pub fn get_shadowRootSlotAssignment(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return dom.reflection.getEnumerated(runtime.DOMString, instance, .{
        .name = "shadowrootslotassignment",
        .keywords = &.{ "named", "manual" },
        .missing = "named",
        .invalid = "named",
    });
}

/// Setter for shadowRootSlotAssignment: reflection sets the content attribute.
pub fn set_shadowRootSlotAssignment(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try dom.reflection.set(runtime.DOMString, instance, .{ .name = "shadowrootslotassignment" }, value);
}
