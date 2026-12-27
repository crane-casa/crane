//! ins653 (GitHub #653, #675, #676; [ruling ins653-2]): a node type's DOM steps are dispatched
//! by its kind (dom.node_steps), and the steps every element shares by a filter tested before any
//! call.
//!
//! - The kinds the tree rows insert (div, section, li, a, p, span, ul, h2, Text) declare no steps:
//!   their insertion and removal read one vtable word and call nothing (the engaged half: the
//!   dispatch skips them). The kinds whose steps the HTML Standard defines by local name declare
//!   theirs, composed base first along the State chain (the not-engaged half: their steps run).
//! - A generic step runs exactly where its filter accepts: a connected-only step is called 0 times
//!   for a detached insertion of a subtree and once per node for a connected one; an elements-only
//!   step never for a Text; a subtree-root step once per removal; before_kind before after_kind.
//!   Red at main: every registered step was called for every node.

const std = @import("std");
const testing = std.testing;
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");

const Node = *runtime.Instance;
const NodeBase = dom.NodeBase;
const node_steps = dom.node_steps;

fn str(text: []const u8) runtime.DOMString {
    return runtime.DOMString.initInterned(text);
}

const Page = struct {
    scope: runtime.BrowserScope,
    ctx: runtime.ContextData,
    document: Node = undefined,
    html: Node = undefined,

    fn open(self: *Page, allocator: std.mem.Allocator) !void {
        interfaces.process_hooks.startHooksForTest();
        self.* = .{ .scope = runtime.BrowserScope.init(allocator), .ctx = try runtime.ContextData.init(allocator, .{}) };
        self.ctx.browser_scope = &self.scope;
        self.document = try interfaces.Document.init(allocator, &self.ctx);
        try dom.document_internals.setContentType(self.document, "text/html");
        try dom.document_internals.setDocumentType(self.document, .html);
        self.html = try self.element("html");
        _ = try interfaces.Node.call_appendChild(self.document, self.html);
    }

    fn close(self: *Page) void {
        interfaces.Document.deinit(self.document);
        dom.teardown_sweeps.runAll(&self.scope);
        self.scope.deinit();
        self.ctx.deinit();
    }

    fn element(self: *Page, name: []const u8) !Node {
        return interfaces.Document.call_createElement(self.document, str(name), .notPassed());
    }

    fn text(self: *Page, data: []const u8) !Node {
        return interfaces.Document.call_createTextNode(self.document, str(data));
    }

    fn add(self: *Page, parent: Node, name: []const u8) !Node {
        const node = try self.element(name);
        _ = try interfaces.Node.call_appendChild(parent, node);
        return node;
    }

    /// A detached li holding an a (with a Text) and a Text: four nodes, the tree rows' shape.
    fn item(self: *Page) !Node {
        const li = try self.element("li");
        const a = try self.add(li, "a");
        _ = try interfaces.Node.call_appendChild(a, try self.text("Item"));
        _ = try interfaces.Node.call_appendChild(li, try self.text(" details"));
        return li;
    }
};

/// How often the test's generic steps ran, and in what order, by filter.
const Count = struct {
    var connected_insertion: usize = 0;
    var element_insertion: usize = 0;
    var root_removing: usize = 0;
    var connected_removing: usize = 0;
    var document_children_changed: usize = 0;
    var late_insertion: usize = 0;
    var order: [8]u8 = undefined;
    var order_len: usize = 0;

    fn reset() void {
        connected_insertion = 0;
        element_insertion = 0;
        root_removing = 0;
        connected_removing = 0;
        document_children_changed = 0;
        late_insertion = 0;
        order_len = 0;
    }

    fn documentChildrenChanged(_: *NodeBase, _: node_steps.ChildrenChange) bool {
        document_children_changed += 1;
        return true;
    }
    fn lateInsertion(_: *NodeBase) bool {
        late_insertion += 1;
        return true;
    }

    fn connectedInsertion(_: *NodeBase) bool {
        connected_insertion += 1;
        return true;
    }
    fn elementInsertion(_: *NodeBase) bool {
        element_insertion += 1;
        return true;
    }
    fn rootRemoving(_: *NodeBase, _: ?*NodeBase) bool {
        root_removing += 1;
        return true;
    }
    fn connectedRemoving(_: *NodeBase, _: ?*NodeBase) bool {
        connected_removing += 1;
        return true;
    }
    fn before(node: *NodeBase) bool {
        if (node.node_type != NodeBase.ELEMENT_NODE) return false;
        if (order_len < order.len) order[order_len] = 'b';
        order_len += 1;
        return true;
    }
    fn after(node: *NodeBase) bool {
        if (node.node_type != NodeBase.ELEMENT_NODE) return false;
        if (order_len < order.len) order[order_len] = 'a';
        order_len += 1;
        return true;
    }
};

test "the kinds the tree rows insert declare no node steps" {
    // One vtable word and a null test per node: nothing is called for them.
    inline for (.{
        interfaces.HTMLDivElement,     interfaces.HTMLSpanElement,      interfaces.HTMLLIElement,
        interfaces.HTMLAnchorElement,  interfaces.HTMLParagraphElement, interfaces.HTMLUListElement,
        interfaces.HTMLHeadingElement, interfaces.HTMLElement,          interfaces.Text,
        interfaces.Comment,            interfaces.DocumentFragment,
    }) |Interface| {
        try testing.expectEqual(@as(?*const anyopaque, null), Interface.vtable.node_steps);
    }
}

/// Whether a step of `which` that `node`'s own kind declares does something for it now, `node` in a tree no document holds and
/// under, or once under, `parent`. A step of a change of the children is not asked: none may be declared.
fn ownStepActs(comptime which: node_steps.DetachedStep, node: Node, parent: *NodeBase) bool {
    const steps = node_steps.ofInstance(node) orelse return false;
    const base = dom.instance_bridge.getNodeBase(node).?;
    return switch (which) {
        .insertion => if (steps.insertion) |step| step(base) else false,
        .removing => if (steps.removing) |step| step(base, parent) else false,
        .children_changed => steps.children_changed != null,
    };
}

/// What the fast fragment parser may give an element of the kind `name` before it is inserted: the attributes that its own
/// steps read. (An image button is not one of those it makes.)
fn given(page: *Page, name: []const u8, which: usize) !?Node {
    const inputs = [_][]const [2][]const u8{
        &.{}, &.{ .{ "type", "checkbox" }, .{ "checked", "" } }, &.{ .{ "type", "radio" }, .{ "name", "r" }, .{ "checked", "" } }, &.{ .{ "value", "v" }, .{ "type", "number" } }, &.{ .{ "src", "x" }, .{ "type", "file" } },
    };
    const images = [_][]const [2][]const u8{ &.{}, &.{ .{ "width", "3" }, .{ "alt", "x" } } };
    const none = [_][]const [2][]const u8{&.{}};
    const lists: []const []const [2][]const u8 = if (std.mem.eql(u8, name, "input")) &inputs else if (std.mem.eql(u8, name, "img")) &images else &none;
    if (which >= lists.len) return null;
    const node = try page.element(name);
    for (lists[which]) |attribute| try interfaces.Element.call_setAttribute(node, str(attribute[0]), .{ .domstring = str(attribute[1]) });
    return node;
}

test "no step acts on a kind the fast fragment parser makes while its tree is detached" {
    // The audit mutation.fast_parser_audited_kinds records (lane parse1's R2 audit, [ruling
    // parse1-14], GitHub #677), held to the steps as they are: the insertion and removing steps that a kind the fast parser
    // makes declares find nothing to do for an element in a tree that no document and no form holds, none declares a children
    // changed step, and every generic one needs a connected node, a document or another kind. A kind added to the list, or a
    // step added to one of its kinds, fails here until the audit is redone. (The steps still registered the legacy way,
    // Element's resource loading and autofocus, are outside this check: their own first test is
    // connectedness.)
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    // The DocumentFragment that holds the tree (a children changed parent), and the Text it makes.
    const fragment = try interfaces.Document.call_createDocumentFragment(page.document);
    defer dom.node_creation.destroyUninserted(fragment);
    const parent = dom.instance_bridge.getNodeBaseUnaudited(fragment) orelse return error.TestExpectedNode;
    try expectNoDetachedStep(fragment, parent);
    try expectNoDetachedStep(try page.add(fragment, "p"), parent);
    _ = try interfaces.Node.call_appendChild(fragment, try page.text("x"));
    try expectNoDetachedStep(parent.lastChild().?.instance(), parent);
    var asked: usize = 0;
    for (dom.mutation.fast_parser_audited_kinds) |name| {
        var which: usize = 0;
        while (try given(&page, name, which)) |node| : (which += 1) {
            _ = try interfaces.Node.call_appendChild(fragment, node);
            try expectNoDetachedStep(node, parent);
            asked += 1;
        }
    }
    try testing.expect(asked >= dom.mutation.fast_parser_audited_kinds.len);
}

fn expectNoDetachedStep(node: Node, parent: *NodeBase) !void {
    const base = dom.instance_bridge.getNodeBaseUnaudited(node) orelse return error.TestExpectedNode;
    inline for (.{ node_steps.DetachedStep.insertion, .removing, .children_changed }) |which| {
        if (ownStepActs(which, node, parent) or node_steps.genericMayActDetached(which, base)) {
            std.debug.print("a {s} step may act on {s} in a detached tree\n", .{ @tagName(which), if (dom.node_creation.elementNames(node)) |names| names.local_name else "a non-element" });
            return error.TestUnauditedStep;
        }
    }
}

/// The steps `Interface`'s vtable declares, or a test failure.
fn stepsOf(comptime Interface: type) !*const node_steps.Steps {
    const steps = Interface.vtable.node_steps orelse return error.TestExpectedSteps;
    return @ptrCast(@alignCast(steps));
}

test "the kinds whose steps the HTML Standard defines by local name declare them" {
    // The element's own HTML element insertion / removing / post-connection / moving steps.
    const track = try stepsOf(interfaces.HTMLTrackElement);
    try testing.expect(track.insertion != null and track.removing != null);
    const base = try stepsOf(interfaces.HTMLBaseElement);
    try testing.expect(base.insertion != null and base.removing != null and base.moving != null);
    // The HTML and SVG style elements and the HTML script element share html's state types (the
    // style block, the script element state), and declare their steps on a state of their own
    // that holds it; img and source each their picture steps ([ruling ins653-8], D5).
    inline for (.{ interfaces.HTMLStyleElement, interfaces.SVGStyleElement }) |Style| {
        const style = try stepsOf(Style);
        try testing.expect(style.insertion != null and style.removing != null and style.children_changed != null);
    }
    const script = try stepsOf(interfaces.HTMLScriptElement);
    try testing.expect(script.post_connection != null and script.children_changed != null and script.removing != null and script.cloning != null);
    inline for (.{ interfaces.HTMLImageElement, interfaces.HTMLSourceElement }) |Picture| {
        const picture = try stepsOf(Picture);
        try testing.expect(picture.insertion != null and picture.removing != null and picture.moving != null);
    }
    // The two style kinds' steps are their own, not one function deciding by kind.
    try testing.expect((try stepsOf(interfaces.HTMLStyleElement)).insertion.? != (try stepsOf(interfaces.SVGStyleElement)).insertion.?);
    const iframe = try stepsOf(interfaces.HTMLIFrameElement);
    try testing.expect(iframe.removing != null and iframe.post_connection != null);
    const dialog = try stepsOf(interfaces.HTMLDialogElement);
    try testing.expect(dialog.insertion != null and dialog.removing != null);
    const option = try stepsOf(interfaces.HTMLOptionElement);
    try testing.expect(option.insertion != null and option.removing != null and option.post_connection != null);
    const template = try stepsOf(interfaces.HTMLTemplateElement);
    // Its contents are cloned by the walk that clones it (node_steps `cloning_contents`), which a nest of templates needs.
    try testing.expect(template.cloning_contents != null and template.cloning == null and template.insertion == null);
    // A media element's own steps and its children's (the source, track and cursor steps run for
    // a node whose PARENT is a media element), reaching audio and video through the State chain.
    inline for (.{ interfaces.HTMLMediaElement, interfaces.HTMLAudioElement, interfaces.HTMLVideoElement }) |Media| {
        const media = try stepsOf(Media);
        try testing.expect(media.insertion != null and media.removing != null);
        try testing.expect(media.child_insertion != null and media.child_removing != null and media.child_moving != null);
    }
}

/// The type names of the levels of `State`'s chain that declare steps, most derived first, as a
/// runtime slice (an empty one fails its length check by name, not the build).
fn levelNames(comptime State: type) []const []const u8 {
    const names = comptime blk: {
        const levels = runtime.nodeStepsLevels(State);
        var out: [levels.len][]const u8 = undefined;
        for (levels, 0..) |Level, i| out[i] = @typeName(Level);
        break :blk out;
    };
    return &names;
}

test "a kind's steps are its State chain's declarations, base first" {
    // The order a node's own steps run in: every level of its chain that declares steps, the base
    // first (runtime.buildVTable composes them, dom.node_steps.Steps.compose joins them).
    var video: []const []const u8 = undefined;
    video = levelNames(interfaces.HTMLVideoElement.State);
    try testing.expectEqual(@as(usize, 2), video.len);
    try testing.expect(std.mem.endsWith(u8, video[0], "HTMLVideoElement.InternalState"));
    try testing.expect(std.mem.endsWith(u8, video[1], "HTMLMediaElement.InternalState"));
    var audio: []const []const u8 = undefined;
    audio = levelNames(interfaces.HTMLAudioElement.State);
    try testing.expectEqual(@as(usize, 1), audio.len);
    try testing.expect(std.mem.endsWith(u8, audio[0], "HTMLMediaElement.InternalState"));
    // Every other kind with steps has them on one level of its own.
    inline for (.{
        interfaces.HTMLTrackElement,  interfaces.HTMLBaseElement,   interfaces.HTMLIFrameElement,
        interfaces.HTMLDialogElement, interfaces.HTMLOptionElement, interfaces.HTMLTemplateElement,
        interfaces.HTMLSelectElement, interfaces.HTMLLinkElement,   interfaces.HTMLMetaElement,
        interfaces.HTMLTitleElement,
    }) |Interface| {
        try testing.expectEqual(@as(usize, 1), levelNames(Interface.State).len);
    }
}

test "a connected-only generic insertion step runs for no node of a detached insertion and once per node of a connected one" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    // The test's steps count every call; a Debug build's audit calls the steps the dispatch skipped
    // too, so it is off while they count (node_steps.overrideAuditForTest).
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerInsertion(.{ .run = &Count.connectedInsertion, .filter = .{ .connected = true } });
    node_steps.registerInsertion(.{ .run = &Count.elementInsertion, .filter = .{ .elements = true } });

    // Detached: a section in no document gets an li (li, a, Text, Text).
    const section = try page.element("section");
    const li = try page.item();
    Count.reset();
    _ = try interfaces.Node.call_appendChild(section, li);
    try testing.expectEqual(@as(usize, 0), Count.connected_insertion);
    // Elements only: the li and the a of the appended subtree, never its two Text nodes.
    try testing.expectEqual(@as(usize, 2), Count.element_insertion);

    // Connected: the section (now holding 5 nodes) goes into the document.
    Count.reset();
    _ = try interfaces.Node.call_appendChild(page.html, section);
    try testing.expectEqual(@as(usize, 5), Count.connected_insertion);
    try testing.expectEqual(@as(usize, 3), Count.element_insertion);
}

test "a subtree-root removing step runs once per removal, and a connected-only one never for a removal from a detached parent" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    // The test's steps count every call; a Debug build's audit calls the steps the dispatch skipped
    // too, so it is off while they count (node_steps.overrideAuditForTest).
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerRemoving(.{ .run = &Count.rootRemoving, .filter = .{ .subtree_root = true } });
    node_steps.registerRemoving(.{ .run = &Count.connectedRemoving, .filter = .{ .connected = true } });

    const list = try page.add(page.html, "ul");
    const li = try page.item();
    _ = try interfaces.Node.call_appendChild(list, li);
    Count.reset();
    _ = try interfaces.Node.call_removeChild(list, li);
    // The li alone is the subtree root; all four nodes were removed from a connected parent.
    try testing.expectEqual(@as(usize, 1), Count.root_removing);
    try testing.expectEqual(@as(usize, 4), Count.connected_removing);

    // From a detached parent: the root step once, the connected-only step not at all.
    const detached = try page.element("ul");
    _ = try interfaces.Node.call_appendChild(detached, li);
    Count.reset();
    _ = try interfaces.Node.call_removeChild(detached, li);
    try testing.expectEqual(@as(usize, 1), Count.root_removing);
    try testing.expectEqual(@as(usize, 0), Count.connected_removing);
    dom.node_creation.destroyUninserted(detached);
}

test "generic steps run before or after the node's kind steps, each in registration order" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    // The test's steps count every call; a Debug build's audit calls the steps the dispatch skipped
    // too, so it is off while they count (node_steps.overrideAuditForTest).
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerInsertion(.{ .run = &Count.after, .phase = .after_kind });
    node_steps.registerInsertion(.{ .run = &Count.before, .phase = .before_kind });

    const div = try page.element("div");
    Count.reset();
    _ = try interfaces.Node.call_appendChild(page.html, div);
    try testing.expectEqualSlices(u8, "ba", Count.order[0..Count.order_len]);
}

test "a document-only generic step runs for a document parent and for no element" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerChildrenChanged(.{ .run = &Count.documentChildrenChanged, .filter = .{ .node_type = NodeBase.DOCUMENT_NODE } });

    Count.reset();
    const comment = try interfaces.Document.call_createComment(page.document, str("c"));
    _ = try interfaces.Node.call_appendChild(page.document, comment);
    try testing.expectEqual(@as(usize, 1), Count.document_children_changed);
    _ = try page.add(page.html, "div");
    try testing.expectEqual(@as(usize, 1), Count.document_children_changed);
    _ = try interfaces.Node.call_removeChild(page.document, comment);
    try testing.expectEqual(@as(usize, 2), Count.document_children_changed);
}

test "a step that needs one of its document's bits runs only once the document has it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerRemoving(.{ .run = &Count.connectedRemoving, .filter = .{ .connected = true, .designations_seen = true } });
    node_steps.registerRemoving(.{ .run = &Count.rootRemoving, .filter = .{ .connected = true, .top_layer_seen = true } });
    node_steps.registerChildrenChanged(.{ .run = &Count.documentChildrenChanged, .filter = .{ .connected = true, .use_trees_seen = true } });
    const bits = dom.instance_bridge.getNodeBase(page.document).?.documentBits();
    try testing.expect(!bits.designations_seen and !bits.top_layer_seen and !bits.use_trees_seen);

    // None: no step runs, for the document's own children either.
    Count.reset();
    _ = try interfaces.Node.call_removeChild(page.html, try page.add(page.html, "div"));
    const comment = try interfaces.Document.call_createComment(page.document, str("c"));
    _ = try interfaces.Node.call_appendChild(page.document, comment);
    try testing.expectEqual(@as(usize, 0), Count.connected_removing);
    try testing.expectEqual(@as(usize, 0), Count.root_removing);
    try testing.expectEqual(@as(usize, 0), Count.document_children_changed);

    // Each bit lets its own step through, and no other's. (The designations' is for a node one ever named.)
    bits.designations_seen = true;
    Count.reset();
    const named = try page.add(page.html, "div");
    dom.instance_bridge.getNodeBase(named).?.child_facts.designated = true;
    _ = try interfaces.Node.call_removeChild(page.html, named);
    try testing.expectEqual(@as(usize, 1), Count.connected_removing);
    try testing.expectEqual(@as(usize, 0), Count.root_removing);
    try testing.expectEqual(@as(usize, 0), Count.document_children_changed);
    bits.top_layer_seen = true;
    bits.use_trees_seen = true;
    Count.reset();
    _ = try interfaces.Node.call_removeChild(page.html, try page.add(page.html, "div"));
    try testing.expectEqual(@as(usize, 0), Count.connected_removing + Count.root_removing);
    dom.instance_bridge.getNodeBase(comment).?.child_facts.designated = true;
    _ = try interfaces.Node.call_removeChild(page.document, comment);
    try testing.expectEqual(@as(usize, 1), Count.connected_removing);
    try testing.expectEqual(@as(usize, 1), Count.root_removing);
    // The div in and out of html, the comment out of the document.
    try testing.expectEqual(@as(usize, 3), Count.document_children_changed);
}

test "a removal from a document that never used what the generic steps clean up calls none" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const div = try page.add(page.html, "div");
    const node = dom.instance_bridge.getNodeBase(div).?;
    // The CSS transitions' waits for an element's style state (lane ins653 D17), popover's and
    // fullscreen's for the top layer, the pointer states' and the focus fixup for a designation. Each
    // waits for this node's own word too (tests/dom/ins653_removed_alone_test.zig).
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.removing, node, true, true));
    // The style resources' waits for one (D17), the use trees' for a use element.
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.children_changed, node, true, false));
    const bits = dom.instance_bridge.getNodeBase(page.document).?.documentBits();
    node.child_facts.styled = true;
    node.child_facts.designated = true;
    bits.element_styles_seen = true;
    bits.style_resources_seen = true;
    try testing.expectEqual(@as(usize, 1), node_steps.genericSteps(.removing, node, true, true));
    try testing.expectEqual(@as(usize, 1), node_steps.genericSteps(.children_changed, node, true, false));
    bits.top_layer_seen = true;
    bits.designations_seen = true;
    bits.use_trees_seen = true;
    try testing.expectEqual(@as(usize, 5), node_steps.genericSteps(.removing, node, true, true));
    try testing.expectEqual(@as(usize, 2), node_steps.genericSteps(.children_changed, node, true, false));
}

test "an inserted element with no content attribute calls no generic insertion step, and one with an attribute the steps that read them" {
    // Red before D14: nonce hiding and the internal resource links ran for every connected element,
    // and two more steps (autofocus, the style resources) for every node, through lists with no
    // filter (lane ins653 D14).
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const base = dom.instance_bridge.getNodeBase;
    const bare = try page.element("div");
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.insertion, base(bare).?, true, true));
    const text = try page.text("t");
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.insertion, base(text).?, true, true));

    // With an attribute no step reads, none either (lane ins653 D19: three until then, autofocus,
    // the style resources and the internal resource links, about 430 instructions an insertion).
    const named = try page.element("div");
    try interfaces.Element.call_setAttribute(named, str("id"), .{ .domstring = str("a") });
    try interfaces.Element.call_setAttribute(named, str("class"), .{ .domstring = str("b") });
    try interfaces.Element.call_setAttribute(named, str("data-x"), .{ .domstring = str("c") });
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.insertion, base(named).?, true, true));
    // An ID or a name is an expect link's to read, once the document has had one.
    base(page.document).?.documentBits().expect_links_seen = true;
    try testing.expectEqual(@as(usize, 1), node_steps.genericSteps(.insertion, base(named).?, true, true));
    base(page.document).?.documentBits().expect_links_seen = false;
    // With one that a step reads: autofocus and the style resources are asked together.
    const styled = try page.element("div");
    try interfaces.Element.call_setAttribute(styled, str("style"), .{ .domstring = str("color: red") });
    try testing.expectEqual(@as(usize, 2), node_steps.genericSteps(.insertion, base(styled).?, true, true));
    // Detached, none of them can act.
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.insertion, base(styled).?, false, true));

    // A shadow host has rare data, and no nonce in it (lane ins653 D25: one step until then).
    const host = try page.element("div");
    _ = try interfaces.Element.call_attachShadow(host, .{ .mode = ._open_ });
    try testing.expect(base(host).?.rare.block() != null);
    try testing.expectEqual(@as(usize, 0), node_steps.genericSteps(.insertion, base(host).?, true, true));
    // A nonce lives in the element's rare data: hidden at insertion for an SVG or MathML element,
    // whose step waits for that.
    const guarded = try page.element("div");
    try interfaces.Element.call_setAttribute(guarded, str("nonce"), .{ .domstring = str("abc") });
    try testing.expect(base(guarded).?.rare.block() != null);
    try testing.expectEqual(@as(usize, 1), node_steps.genericSteps(.insertion, base(guarded).?, true, true));
}

test "a step for elements with a named attribute runs for those that have one in no namespace, and no other" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerInsertion(.{ .run = &Count.connectedInsertion, .filter = .{ .elements = true, .connected = true, .named = .of(&.{ "title", "onclick" }) } });

    const Case = struct { namespace: ?[]const u8 = null, name: []const u8, runs: usize };
    for ([_]Case{
        .{ .name = "title", .runs = 1 },
        .{ .name = "onclick", .runs = 1 },
        .{ .name = "class", .runs = 0 },
        .{ .name = "data-title", .runs = 0 },
        // A static name, in a namespace: another attribute.
        .{ .namespace = "http://www.w3.org/1999/xlink", .name = "xlink:title", .runs = 0 },
        .{ .namespace = "urn:x", .name = "title", .runs = 0 },
    }) |case| {
        const span = try page.element("span");
        try interfaces.Element.call_setAttributeNS(span, if (case.namespace) |namespace| str(namespace) else null, str(case.name), .{ .domstring = str("x") });
        Count.reset();
        _ = try interfaces.Node.call_appendChild(page.html, span);
        try testing.expectEqual(case.runs, Count.connected_insertion);
        // One the step looked past, then one it is for (setAttribute would find the title of another
        // namespace by its qualified name and change that).
        try interfaces.Element.call_setAttributeNS(span, null, str("title"), .{ .domstring = str("y") });
        _ = try interfaces.Node.call_removeChild(page.html, span);
        Count.reset();
        _ = try interfaces.Node.call_appendChild(page.html, span);
        try testing.expectEqual(@as(usize, 1), Count.connected_insertion);
    }
    // No attribute at all, and no element at all.
    Count.reset();
    const div = try page.add(page.html, "div");
    _ = try interfaces.Node.call_appendChild(div, try page.text("t"));
    try testing.expectEqual(@as(usize, 0), Count.connected_insertion);
}

test "a step for elements with a content attribute runs for no other node" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    const no_audit = node_steps.overrideAuditForTest(false);
    defer no_audit.restore();
    node_steps.registerInsertion(.{ .run = &Count.connectedInsertion, .filter = .{ .elements = true, .connected = true, .attributes = true } });

    Count.reset();
    const div = try page.add(page.html, "div");
    _ = try interfaces.Node.call_appendChild(div, try page.text("t"));
    try testing.expectEqual(@as(usize, 0), Count.connected_insertion);

    const span = try page.element("span");
    try interfaces.Element.call_setAttribute(span, str("title"), .{ .domstring = str("x") });
    _ = try interfaces.Node.call_appendChild(div, span);
    try testing.expectEqual(@as(usize, 1), Count.connected_insertion);

    // Its last attribute gone, an element may still be asked (its list may stay): never missed.
    _ = try interfaces.Node.call_removeChild(div, span);
    try interfaces.Element.call_setAttribute(span, str("lang"), .{ .domstring = str("en") });
    _ = try interfaces.Node.call_appendChild(div, span);
    try testing.expectEqual(@as(usize, 2), Count.connected_insertion);
}

/// Steps that give an element its first attribute during its own insertion.
const Late = struct {
    fn name(node: *NodeBase) bool {
        const element = node.registeredInstance() orelse return false;
        if (dom.element_data.of(element).?.getAttributeCount() != 0) return false;
        dom.element_attributes.set(element, "title", "", .{}) catch return false;
        return true;
    }
};

test "an attribute an earlier step of the same insertion added lets the steps after it run" {
    const filter: node_steps.Filter = .{ .elements = true, .connected = true };
    var for_attributes = filter;
    for_attributes.attributes = true;
    var for_named = filter;
    for_named.named = .of(&.{"title"});
    // The step that adds the attribute runs in the phase before the one that reads it, then in the
    // same phase; the one that reads it is for any attribute, then for that one alone.
    for ([_]node_steps.Phase{ .before_kind, .after_kind }) |phase| for ([_]node_steps.Filter{ for_attributes, for_named }) |reads| {
        var page: Page = undefined;
        try page.open(testing.allocator);
        defer page.close();
        const registries = dom.mutation.overrideRegistriesForTest();
        defer registries.restore();
        const no_audit = node_steps.overrideAuditForTest(false);
        defer no_audit.restore();
        node_steps.registerInsertion(.{ .run = &Late.name, .filter = filter, .phase = phase });
        node_steps.registerInsertion(.{ .run = &Count.connectedInsertion, .filter = reads, .phase = .after_kind });
        Count.reset();
        _ = try page.add(page.html, "div");
        try testing.expectEqual(@as(usize, 1), Count.connected_insertion);
        // Detached, neither runs.
        const div = try page.element("div");
        _ = try page.add(div, "p");
        try testing.expectEqual(@as(usize, 1), Count.connected_insertion);
    };
}

test "a step registered after others have dispatched runs from the next dispatch on: each registration enters its phase's table" {
    // The table of a phase is rebuilt by each registration, in the same write - which the hook
    // slot allows only during the process start or into a test's override (src/process/hook.zig
    // `installing`; a registration after start panics in every build). A Debug build checks the
    // table against the steps at every dispatch (node_steps.auditTable), with the audit on here.
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const registries = dom.mutation.overrideRegistriesForTest();
    defer registries.restore();
    _ = try page.add(page.html, "div");
    // With the audit on, a step that acts must be one the dispatch runs: off while it counts.
    {
        const no_audit = node_steps.overrideAuditForTest(false);
        defer no_audit.restore();
        node_steps.registerInsertion(.{ .run = &Count.lateInsertion, .filter = .{ .elements = true, .connected = true } });
        Count.reset();
        _ = try page.add(page.html, "p");
        try testing.expectEqual(@as(usize, 1), Count.late_insertion);
        const detached = try page.element("span");
        _ = try interfaces.Node.call_appendChild(detached, try page.element("b"));
        try testing.expectEqual(@as(usize, 1), Count.late_insertion);
        _ = try interfaces.Node.call_appendChild(page.html, detached);
        try testing.expectEqual(@as(usize, 3), Count.late_insertion);
    }
}

test "a Kind matches the interface it was made from and the interfaces derived from it" {
    var page: Page = undefined;
    try page.open(testing.allocator);
    defer page.close();
    const Kind = node_steps.Kind;
    try testing.expect(Kind.of(interfaces.Document.State).matches(page.document));
    try testing.expect(Kind.of(interfaces.Node.State).matches(page.document));
    const div = try page.add(page.html, "div");
    try testing.expect(Kind.of(interfaces.HTMLElement.State).matches(div));
    try testing.expect(Kind.of(interfaces.Element.State).matches(div));
    try testing.expect(!Kind.of(interfaces.HTMLMediaElement.State).matches(div));
    try testing.expect(!Kind.of(interfaces.Document.State).matches(div));
    const video = try page.add(page.html, "video");
    try testing.expect(Kind.of(interfaces.HTMLMediaElement.State).matches(video));
    try testing.expect(Kind.of(interfaces.HTMLVideoElement.State).matches(video));
    const style = try page.add(page.html, "style");
    try testing.expect(Kind.of(interfaces.HTMLStyleElement.State).matches(style));
}
