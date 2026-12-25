//! DOM create-an-element and flatten-element-creation-options algorithms.
const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const webidl = @import("webidl");
const dom = @import("dom");
const core = @import("html_core");
const driver = @import("driver.zig");
const Construction = @import("construction.zig").Construction;
const ce = dom.custom_elements;
pub const Creation = ce.Creation;
pub const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";
const mathml_namespace = "http://www.w3.org/1998/Math/MathML";

pub const FlattenedOptions = struct {
    registry: ?*runtime.Instance,
    is_value: ?[]u8 = null,

    pub fn deinit(self: FlattenedOptions, allocator: std.mem.Allocator) void {
        if (self.is_value) |value| allocator.free(value);
    }
};

/// createElement's and createElementNS's `options`, `(DOMString or
/// ElementCreationOptions)`, as the binding converted it (WebIDL 3.2.25:
/// undefined, null and any Object are the dictionary, its members read in
/// lexicographic order - customElementRegistry, then is; anything else the
/// legacy DOMString, converted and never used).
pub const CreationOptions = struct {
    /// ElementCreationOptions' customElementRegistry: not passed, or the
    /// registry given - null included (an explicit null registry).
    registry: webidl.Opt(?*runtime.Instance) = .notPassed(),
    /// ElementCreationOptions' is, BORROWED, or null.
    is_value: ?[]const u8 = null,
};

/// DOM "flatten element creation options", after the WebIDL conversion.
pub fn flatten(document: *runtime.Instance, options: CreationOptions) !FlattenedOptions {
    var result: FlattenedOptions = .{ .registry = try interfaces.Document.get_customElementRegistry(document) };
    errdefer result.deinit(document.ctx.allocator);
    const explicit = options.registry.was_passed;
    if (explicit) result.registry = options.registry.value;
    if (options.is_value) |is_value| result.is_value = try document.ctx.allocator.dupe(u8, is_value);
    // DOM flatten steps 3.2.1–3.2.3.
    if (explicit) {
        if (result.is_value != null) return error.NotSupportedError;
        if (result.registry) |registry| {
            if (!ce.isScoped(registry) and registry != try interfaces.Document.get_customElementRegistry(document)) return error.NotSupportedError;
        }
    }
    return result;
}

pub fn create(requested: Creation) !*runtime.Instance {
    var options = requested;
    const realm = options.document.ctx;
    // Steps 2–3: null is an explicit association, distinct from "default".
    const registry = switch (options.registry) {
        .default => try interfaces.Document.get_customElementRegistry(options.document),
        .explicit => |value| value,
    };
    options.registry = .{ .explicit = registry };
    const definition = ce.lookup(registry, options.namespace, options.local_name, options.is_value);
    if (definition) |found| {
        const held = found.retain();
        defer held.deinit();
        if (!found.isAutonomous()) {
            // Step 4: customized built-ins start as their built-in interface.
            const element = try createInternal(options, .undefined, .appropriate);
            if (options.synchronous) {
                const root = engine.retainValue(realm, .{ .instance = element }) catch |err| {
                    dom.node_creation.destroyUninserted(element);
                    return err;
                };
                var transferred = false;
                defer if (!transferred) root.release();
                if (try @import("../upgrade.zig").upgradeElement(element, found)) |exception| {
                    defer exception.release();
                    reportConstructionError(realm, found, exception.value);
                }
                if (!realm.hasEngine()) return error.InvalidStateError;
                transferred = true;
                try driver.keepReturned(realm, root);
            } else {
                driver.enqueueUpgrade(element, found) catch |err| {
                    dom.node_creation.destroyUninserted(element);
                    return err;
                };
            }
            return element;
        }
        if (options.synchronous) return constructElement(options, registry, found, .frame);
        // Step 5.2: autonomous elements have HTMLElement, then enqueue upgrade.
        var autonomous = options;
        autonomous.is_value = null;
        const element = try createInternal(autonomous, .undefined, .autonomous);
        errdefer dom.node_creation.destroyUninserted(element);
        try driver.enqueueUpgrade(element, found);
        return element;
    }
    // Step 6: absent a definition, valid HTML custom names and is values can
    // be upgraded later; all other elements are already defined (uncustomized).
    const is_html = if (options.namespace) |namespace| std.mem.eql(u8, namespace, html_namespace) else false;
    const state: ce.State = if (is_html and (dom.names.isValidCustomElementName(options.local_name) or options.is_value != null)) .undefined else .uncustomized;
    return createInternal(options, state, .appropriate);
}

/// `document.createElement(name)` for a name the document has made a custom element of, of `definition`, with no options (GitHub
/// #951): createElement's steps 1 and 2 leave the name of a definition as it is, which is a valid custom element name and so has no
/// uppercase; step 3 gives the document's registry, where the definition was found; step 4 the HTML namespace; and step 5 is create an
/// element's step 5.1. For a binding call that does nothing else (dom.custom_elements.construct).
pub fn construct(document: *dom.NodeBase, definition: *ce.Definition) !*runtime.Instance {
    const held = definition.retain();
    defer held.deinit();
    const registry = definition.liveRegistry() orelse return error.InvalidStateError;
    return constructElement(.{
        .document = document.instance(),
        .local_name = definition.local_name,
        .namespace = html_namespace,
        .registry = .{ .explicit = registry },
        .synchronous = true,
    }, registry, definition, .binding_call);
}

/// Create an element step 5.1, the synchronous custom elements flag set, for the autonomous custom element `found` defines in `registry`.
/// The caller holds `found`; `keeper` keeps what is answered (engine.ElementKeeper).
fn constructElement(options: Creation, registry: ?*runtime.Instance, found: *ce.Definition, keeper: engine.ElementKeeper) !*runtime.Instance {
    const realm = options.document.ctx;
    // A client has switched the page's scripts off, its classes too (html.emulated_scripting): as for one that throws, as in Blink.
    if (runtime.TabScope.scriptingDisabled(realm)) return failedElement(options);
    const completion = constructed: {
        // Steps 5.1.1-5.1.3.
        var construction: Construction = undefined;
        try construction.begin(realm, found);
        defer construction.end();
        construction.document = currentDocumentNode(options.document);
        const completion = try construction.run(keeper);
        // One that the construction made itself has the HTML namespace, the registry and the state it has to have, and no prefix and
        // no is value (steps 5.1.4.1-3 and 9-11). What the class can have changed is asked at once (steps 5.1.4.4-8), and by the steps
        // when it did. (An element that is upgraded, which a class gives that makes its own before super(), can have an is value.)
        if (construction.gave_it and options.prefix == null and dom.prepared_elements.isAsConstructed(completion.normal.value, options.document)) return completion.normal.value;
        break :constructed completion;
    };
    switch (completion) {
        .throw => |exception| {
            defer exception.release();
            reportConstructionError(realm, found, exception.value);
        },
        .normal => |held| {
            var transferred = false;
            defer if (!transferred) held.release(realm.allocator);
            const element = held.value;
            if (try validateConstructed(options, element)) |exception| {
                defer exception.release();
                reportConstructionError(realm, found, exception.value);
            } else {
                const data = ce.get(element) orelse return error.InvalidStateError;
                // Steps 5.1.4.9–5.1.4.11.
                try ce.initialize(element, options.prefix, null, data.state);
                try ce.setElementRegistry(element, registry);
                // Owned keeps the custom wrapper alive across the
                // generated CEReactions.end and return conversion;
                // held.value (*runtime.Instance) holds no allocation of its
                // own so transferring held.js moves all owned resources out
                // of `held`.
                transferred = true;
                try driver.keepReturned(realm, held.js);
                return element;
            }
        },
    }
    if (!realm.hasEngine()) return error.InvalidStateError;
    return failedElement(options);
}

/// Step 5.1.4, exception substep 2: a fresh failed unknown element.
fn failedElement(options: Creation) !*runtime.Instance {
    var fallback = options;
    fallback.is_value = null;
    return createInternal(fallback, .failed, .unknown);
}

/// `document`'s node, when it is its realm's global object's associated Document: where the HTML element constructors make elements
/// of that realm (HTML 3.2.3 step 9.2).
fn currentDocumentNode(document: *runtime.Instance) ?*dom.NodeBase {
    const record = document.ctx.getRealm() orelse return null;
    const window: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if ((interfaces.Window.get_document(window) catch return null) != document) return null;
    return dom.instance_bridge.getNodeBase(document);
}

/// node650 (GitHub #650): the interface of the known HTML element
/// `local_name` names, when an HTML document's createElement may take the
/// name as it is, or null for every name DOM's full steps must see.
///
/// A name in HTML's element table (element_interface.forLocalName steps 1-4)
/// is a valid element local name and already ASCII-lowercase - the table's
/// names are, and the match is exact - so createElement's steps 1-2 leave it
/// unchanged. It is never a valid custom element name (none has a hyphen;
/// forLocalName's step 6 answers HTMLElement for those, refused here): so
/// with no `is` value, "look up a custom element definition" (HTML 4.13.4)
/// finds nothing in any registry, and create-an-element's step 6 sets the
/// state "uncustomized". Uppercase, unknown and custom names, and any
/// options, take the full steps (`create`).
///
/// Blink tries its generated factory on the raw name first and "bypasses
/// string validation, lowercasing, and custom element checks" on a hit
/// (Document::CreateElementForBinding, document.cc); WebKit tries
/// createKnownElement first and validates only an unknown name
/// (createHTMLElementWithNameValidation, Document.cpp); Gecko lowercases
/// only a name that is not lowercase already (Document::CreateElement).
pub fn knownHtmlTag(local_name: []const u8) ?core.element_interface.ElementInterface {
    // Every HTML element name is ASCII lower alphas and digits (h1-h6): a
    // name with any other byte - an upper alpha, a hyphen - is none, and is
    // refused with no table lookup (a custom element name's lookup was 0.3 k
    // of createElement('x-y'): the table's miss, then forLocalName's step 6).
    if (local_name.len == 0) return null;
    for (local_name) |c| {
        if (!std.ascii.isLower(c) and !std.ascii.isDigit(c)) return null;
    }
    const which = core.element_interface.forLocalName(local_name);
    if (which == .HTMLUnknownElement) return null;
    return which;
}

/// DOM createElement steps 3-5 for a name `knownHtmlTag` answered `which`
/// for, in an HTML document, with no options (node650, GitHub #650): step
/// 3's flattening gives the document's registry and no `is` value; step 4's
/// namespace is HTML's; step 5 creates the element, which - as
/// `knownHtmlTag` says - no definition matches: create-an-element step 6,
/// state "uncustomized", the element interface for the name.
pub fn createKnownHtml(document: *runtime.Instance, which: core.element_interface.ElementInterface, local_name: []const u8) !*runtime.Instance {
    const realm = document.ctx;
    // Step 3 (flatten): no options - the document's registry, no `is`.
    const registry = try interfaces.Document.get_customElementRegistry(document);
    const element = switch (which) {
        inline else => |interface| try @field(interfaces, @tagName(interface)).init(realm.allocator, realm),
    };
    errdefer dom.node_creation.destroyUninserted(element);
    try finishInternal(element, .{
        .document = document,
        .local_name = local_name,
        .namespace = html_namespace,
        .is_value = null,
        .registry = .{ .explicit = registry },
        .synchronous = true,
    }, .uncustomized);
    prepare(document, which, local_name, element);
    return element;
}

/// `document`'s next element of the name `local_name` is made as `element` was (dom.prepared_elements).
noinline fn prepare(document: *runtime.Instance, which: core.element_interface.ElementInterface, local_name: []const u8, element: *const runtime.Instance) void {
    const place = dom.prepared_elements.placeIn(.html, local_name) orelse return;
    switch (which) {
        inline else => |interface| dom.prepared_elements.learn(document, place, @field(interfaces, @tagName(interface)), element),
    }
}

/// DOM "internal createElementNS steps" 2 and 3 for a name of SVG's or MathML's element names with no prefix and no options (lane bind621,
/// GitHub #926), in any document: step 1 found nothing to split and nothing to refuse, for each of those names is a valid element local name.
/// Step 2's flattening gives the document's registry and no `is` value. Step 3 creates the element, which no definition matches ("look up
/// a custom element definition" step 2: "if namespace is not the HTML namespace, return null") and whose state is "uncustomized"
/// (create-an-element step 6). `place` is the name's.
pub fn createKnownForeign(document: *runtime.Instance, comptime namespace: dom.CallText.Tabled, local_name: []const u8, place: dom.prepared_elements.Place) !*runtime.Instance {
    switch (namespace) {
        .html => @compileError("createKnownHtml's"),
        .svg => switch (@import("../svg_element_interface.zig").forLocalName(local_name)) {
            inline else => |which| return createAndPrepare(document, @field(interfaces, @tagName(which)), svg_namespace, local_name, place),
        },
        .mathml => return if (std.mem.eql(u8, local_name, "a"))
            createAndPrepare(document, interfaces.MathMLAnchorElement, mathml_namespace, local_name, place)
        else
            createAndPrepare(document, interfaces.MathMLElement, mathml_namespace, local_name, place),
    }
}

fn createAndPrepare(document: *runtime.Instance, comptime Which: type, namespace: []const u8, local_name: []const u8, place: dom.prepared_elements.Place) !*runtime.Instance {
    const realm = document.ctx;
    const registry = try interfaces.Document.get_customElementRegistry(document);
    const element = try Which.init(realm.allocator, realm);
    errdefer dom.node_creation.destroyUninserted(element);
    try finishInternal(element, .{
        .document = document,
        .local_name = local_name,
        .namespace = namespace,
        .is_value = null,
        .registry = .{ .explicit = registry },
        .synchronous = true,
    }, .uncustomized);
    dom.prepared_elements.learn(document, place, Which, element);
    return element;
}

pub const Interface = enum { appropriate, autonomous, unknown };

/// DOM create-an-element-internal steps 1–4. No script-visible setters run.
pub fn createInternal(options: Creation, state: ce.State, interface: Interface) !*runtime.Instance {
    const realm = options.document.ctx;
    const is_html = if (options.namespace) |namespace| std.mem.eql(u8, namespace, html_namespace) else false;
    const is_svg = if (options.namespace) |namespace| std.mem.eql(u8, namespace, svg_namespace) else false;
    const is_mathml = if (options.namespace) |namespace| std.mem.eql(u8, namespace, mathml_namespace) else false;
    const element = if (interface == .autonomous)
        try interfaces.HTMLElement.init(realm.allocator, realm)
    else if (interface == .unknown)
        try interfaces.HTMLUnknownElement.init(realm.allocator, realm)
    else if (is_html)
        try @import("../parser_script_execution.zig").createHTMLElement(realm.allocator, realm, options.local_name)
    else if (is_svg)
        try switch (@import("../svg_element_interface.zig").forLocalName(options.local_name)) {
            inline else => |which| @field(interfaces, @tagName(which)).init(realm.allocator, realm),
        }
    else if (is_mathml and std.mem.eql(u8, options.local_name, "a"))
        try interfaces.MathMLAnchorElement.init(realm.allocator, realm)
    else if (is_mathml)
        try interfaces.MathMLElement.init(realm.allocator, realm)
    else
        try interfaces.Element.init(realm.allocator, realm);
    errdefer dom.node_creation.destroyUninserted(element);
    try finishInternal(element, options, state);
    return element;
}

/// Create-an-element-internal's steps after the element interface's object
/// is made: the namespace, prefix and local name, the node document, the
/// custom element state and `is` value, and the registry.
fn finishInternal(element: *runtime.Instance, options: Creation, state: ce.State) !void {
    // Step 1's namespace, prefix and local name, at once: one name record.
    try dom.node_creation.setElementQualifiedNames(element, options.namespace, options.prefix, options.local_name);
    try dom.node_document.set(element, options.document);
    try ce.initialize(element, options.prefix, options.is_value, state);
    try ce.setElementRegistry(element, switch (options.registry) {
        .default => try interfaces.Document.get_customElementRegistry(options.document),
        .explicit => |value| value,
    });
}

fn validateConstructed(options: Creation, element: *runtime.Instance) !?engine.Owned {
    const realm = options.document.ctx;
    // Steps 5.1.4.4–5.1.4.8: validate only after constructing C.
    // (The HTMLElement interface check ran during CustomElementConstructor.construct.)
    if (dom.element_attributes.count(element) != 0 or
        (try interfaces.Node.get_firstChild(element)) != null or
        (try interfaces.Node.get_parentNode(element)) != null or
        (try interfaces.Node.get_ownerDocument(element)) != options.document)
        return try engine.createDOMException(realm, "NotSupportedError", "Custom element constructor changed the element's attributes, children, parent, or document");
    var local_name = try interfaces.Element.get_localName(element);
    defer local_name.deinit(element.ctx.allocator);
    if (!std.mem.eql(u8, local_name.asSlice(), options.local_name))
        return try engine.createDOMException(realm, "NotSupportedError", "Custom element constructor returned the wrong local name");
    return null;
}

fn reportConstructionError(fallback: runtime.Context, definition: *ce.Definition, value: runtime.JSValue) void {
    const realm = if (engine.capabilities.exact_function_realm != .unsupported)
        engine.functionRealm(definition.constructorValue()) orelse fallback
    else
        fallback;
    if (!realm.hasEngine()) return;
    driver.reportThrown(realm, value);
}
