//! Implementation for HTMLLinkElement interface
//!
//! Spec: HTML Standard § 4.2.4 The link element
//! https://html.spec.whatwg.org/multipage/semantics.html#the-link-element
//!
//! The reflected attributes are the generated interface's, but for the four
//! limited to only known values, which are here. What else is here is the
//! stylesheet link type (4.6.7.23), the preload link type (4.6.7.20) and
//! the modulepreload link type (4.6.7.12):
//! the appropriate times to fetch and process them - the element becoming
//! browsing-context connected, and its href, rel, crossorigin, as, type and
//! disabled attributes changing - and the fetch, whose load, with a style
//! sheet's critical subresources, and whose load or error event are
//! `style_sheet_loading`'s.
//!
//! Icons are fetched for top-level documents, with no page-load delay,
//! link load/error event, or image decoding (4.6.8.9).
//!
//! Not modelled, stated: other external resource link types (manifest,
//! ...) fetch nothing; a preload fills no map of preloaded
//! resources, and a modulepreload no module map, so what they fetched is
//! fetched again by its consumer; alternative style sheets are fetched as any other;
//! a stylesheet link the parser made, or one whose blocking attribute says
//! `render`, blocks rendering while it loads (style_sheet_loading). `sheet`
//! is the sheet's CSSStyleSheet object
//! (dom.style.objects), which the element keeps until the sheet is removed. Parser-created enabled stylesheets enter
//! their document's script-blocking set until their load event finishes.
//!
//! The expect link type (4.6.8.6) is an internal resource link: "process
//! internal resource link" blocks rendering on the element until the element
//! its href indicates is connected and parsed. The element installs that
//! algorithm into dom.document_rendering, whose "process internal resource
//! links" the parser's pops, the HTML insertion steps, id and name changes
//! and the end of parsing run.

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const typedefs = @import("typedefs");
const enums = @import("enums");
const dictionaries = @import("dictionaries");
const callbacks = @import("callbacks");
const HTMLLinkElement = interfaces.HTMLLinkElement;

// Everything the element reads of its HTMLElement, Element and Node state,
// it reads through the generated interfaces: no impl is named here. The
// load of its style sheet is HTML's (src/html/style_sheet_loading.zig).
const style_sheet_loading = @import("html").style_sheet_loading;
const icon_loading = @import("html").icon_loading;
// The final sweep's exit for the element's style sheet (`sweepLive`).
const style_block = @import("html").style_block;

// The hooks the element installs its steps into: the attribute change steps
// (DOM 4.9), the insertion and removing steps (DOM 4.2.3), and the load
// delay its style sheets put on their document (dom.style_sheet_owners).
const dom_module = @import("dom");
const instance_bridge = dom_module.instance_bridge;
const NodeBase = dom_module.NodeBase;

const log = std.log.scoped(.link);

pub const State = HTMLLinkElement.State;

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

/// The element's own state. relList, the DOMTokenList, is the generated
/// interface's ([SameObject]).
pub const InternalState = struct {
    /// Kept by value in the element's own State (runtime.OwnState), and made when something needs it: the parser makes the element, it comes to a
    /// document, or its disabled attribute goes (`getInternal`). A link that a page makes and gives its attributes has none yet.
    pub const embedded_in_state = true;
    /// One that has it goes through its chain: a load, a document's style engine or its render-blocking set may name the element.
    pub const plain_teardown: dom_module.plain_teardown.Level = .nothing_until_made;

    /// The link element's DOM steps, dispatched by kind (dom.node_steps;
    /// GitHub #653/#676): its insertion steps run as its post-connection steps.
    pub const node_steps: dom_module.node_steps.Steps = .{ .post_connection = &insertionSteps, .removing = &removingSteps, .attribute_changed = .ofQuiet(Stepped, attributeChangeSteps, changesQuietly) };

    /// The stylesheet link's load (`style_sheet_loading`), by name, while it
    /// fetches or its event waits.
    load: style_sheet_loading.Name = .none,
    /// HTML 4.2.7: these are creation-time facts, unaffected by later rel
    /// or disabled changes. Adoption into another document is excluded.
    parser_document: ?*runtime.Instance = null,
    parser_document_generation: u64 = 0,
    enabled_at_creation: bool = false,
    explicitly_enabled: bool = false,
    /// The element's associated CSS style sheet (the stylesheet link type's
    /// "process the linked resource" step 4), owned; null when it has none.
    sheet: ?*dom_module.style.SheetRecord = null,
    /// The document whose style engine applies it, with its generation.
    sheet_document: ?*runtime.Instance = null,
    sheet_document_generation: u64 = 0,
    /// What its document has the sheet in, for the next link to it (dom.document_resources): a reference, and one of its users.
    sheet_resource: ?*dom_module.document_resources.Entry = null,
};

/// In this interface's own State, by value (runtime.OwnState).
const Own = runtime.OwnState(State, InternalState);

/// What the state of a link that has none would say.
const untouched: InternalState = .{};

/// The state of `instance`, a link, for a reader.
fn stateOf(instance: *runtime.Instance) *const InternalState {
    return Own.get(instance) orelse &untouched;
}

/// The state of `instance`, made now where it has none; null for what is no link element.
fn getInternal(instance: *runtime.Instance) ?*InternalState {
    if (Own.get(instance)) |made| return made;
    const internal = Own.create(instance) catch return null;
    internal.* = .{};
    return internal;
}

fn isLink(instance: *const runtime.Instance) bool {
    return instance.stateAs(State) != null;
}

/// dom.teardown_sweeps: a link still alive at its Browser's end - held past
/// every realm's end, so its deinit never ran - gives back its style
/// sheet: a link held past every realm's end keeps the sheet a finished
/// fetch gave it, and its entry in its document's owner list, which nothing
/// else released (GH #414, tests/html/sweep414_link_pi_final_sweep_test.zig;
/// style_block.releaseSweptSheet, the style element's exit too). A load still
/// in flight ends with the loader. Its State block and slot go after it, at
/// the scope's end (BrowserScope.releaseSweptNodes). A walk of the Browser's
/// live objects (SlabAllocator.iterateLive): at its end no other thread
/// makes or frees them.
fn sweepLive(scope: *runtime.BrowserScope) void {
    var live = scope.slab.iterateLive();
    while (live.next()) |instance| {
        const internal = Own.get(instance) orelse continue;
        if (internal.sheet) |record| {
            internal.sheet = null;
            style_block.releaseSweptSheet(record, internal.sheet_document, internal.sheet_document_generation);
            internal.sheet_document = null;
        }
        Own.remove(instance);
    }
}

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    dom_module.teardown_sweeps.install(.element_types, &sweepLive);
    style_sheet_loading.installDocumentAbort();
    icon_loading.installDocumentAbort();
    // CSSOM insertRule()'s @import: the loader fetches its sheet.
    style_sheet_loading.installImportInserted();
    dom_module.attribute_change_steps.install("link", InternalState.node_steps.attribute_changed.?);
    dom_module.style_sheet_owners.installLoadDelay(.{ .delays = &style_sheet_loading.delaysLoadEvent, .blocks_scripts = &style_sheet_loading.blocksScripts });
    dom_module.style_sheet_owners.installLinkParserSteps(&createdByParser);
    dom_module.style_sheet_owners.installSheetRecord(&sheetOf);
    // The CSS style sheet the element owns, which the style engine applies.
    dom_module.style.hooks.install(.{ .link_sheet_of = &sheetOf, .link_sheet_arrived = &sheetArrived });
    // The expect link type (4.6.8.6): its processing, reached from the
    // document's render-blocking set; the HTML insertion steps' step 3; and
    // the attribute change steps that keep expect links current with id and
    // name changes - on every element an expect link can indicate.
    dom_module.document_rendering.installInternalResourceLinks(.{ .process = &processFromSet });
    // For a document that has had an expect link (document_rendering.blockExpectLink): the step
    // processes the document's own set of them, which is empty in every other document.
    dom_module.node_steps.registerInsertion(.{ .run = &htmlInsertionSteps, .filter = .{ .elements = true, .connected = true, .expect_links_seen = true }, .phase = .after_kind });
    // Of a document in which an expect link waits: `expect_links_seen`. And of an element in it (document_rendering.
    // canBeIndicated): a copy has nothing to indicate before it is inserted.
    const indicator: dom_module.attribute_change_steps.AttributeSteps = .{ .change = &indicatorAttributeChanged, .only_where = .{ .expect_links_seen = true }, .in_document_alone = true };
    dom_module.attribute_change_steps.installForAttribute(html_namespace, "id", indicator);
    dom_module.attribute_change_steps.installForAttribute(svg_namespace, "id", indicator);
    dom_module.attribute_change_steps.installForAttribute(html_namespace, "name", indicator);
}

const html_namespace = "http://www.w3.org/1999/xhtml";
const svg_namespace = "http://www.w3.org/2000/svg";

/// HTMLLinkElement's own teardown: its style sheet's load ends with it. The generated chain runs HTMLElement's after it.
pub fn deinitOwn(instance: *runtime.Instance) void {
    if (Own.get(instance)) |internal| {
        style_sheet_loading.elementGone(instance, internal.load);
        removeSheet(internal);
        // Erase borrowed render-blocking membership before this element's
        // identity can end.
        dom_module.document_rendering.unblock(instance);
    }
    Own.remove(instance);
}

/// Constructor implementation
/// This is called when the interface is constructed from JavaScript
pub fn call_constructor(instance: *runtime.Instance) !void {
    _ = instance;
}

// ============================================================================
// The stylesheet link: when to fetch and process it
// ============================================================================

/// The "appropriate times to fetch and process" the element's external
/// resource link: whatever load the element had is stale - "it has become
/// appropriate to fetch it again", or the element "no longer creates an
/// external resource link that contributes to the styling processing model"
/// - and ends without its event; then, if the element is browsing-context
/// connected and creates a stylesheet link, "default fetch and process the
/// linked resource"; if it creates a preload link, the preload link type's
/// steps.
fn fetchAndProcess(element: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    // Establish the replacement before releasing the old blocker: releasing
    // can resume a parser script, which must see the new sheet's membership.
    const previous_load = internal.load;
    internal.load = .none;
    // Whoever sets the address of a link again asks for the sheet anew, as in all three browsers.
    const is_again = !previous_load.isNone() or internal.sheet != null;
    defer if (!previous_load.isNone()) style_sheet_loading.cancel(element, previous_load);
    // A link that no longer creates a stylesheet link loses its sheet; one
    // that fetches again keeps it until the new one arrives (the stylesheet
    // link type's "process the linked resource" step 3).
    if (!createsStyleSheetLink(element)) removeSheet(internal);
    // "Browsing-context connected": connected, and its document has a
    // browsing context.
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    if ((interfaces.Document.get_defaultView(document) catch null) == null) return;
    // "Create link options from element": snapshot the request metadata.
    // A link with no href, or an empty one, defines no link, but for a preload of a picture whose sources are in imagesrcset.
    const kind = linkType(element);
    const preload: ?link_preload.Wanted = if (kind == .preload) (wantedPreload(element, document) orelse return) else null;
    const href = if (preload) |wanted| wanted.href else (attribute(element, "href") orelse return);
    if (href.len == 0) return;
    const options: style_sheet_loading.LinkOptions = .{
        .parser_created = parserCreated(internal, element),
        .href = href,
        .cors = style_sheet_loading.CorsSetting.fromAttribute(attribute(element, "crossorigin")),
        .referrer_policy = referrerPolicyState(attribute(element, "referrerpolicy")),
        .nonce = dom_module.attribute_change_steps.readForAttribute(element, "http://www.w3.org/1999/xhtml", "nonce") orelse "",
        .integrity = attribute(element, "integrity") orelse "",
        .fetch_priority = blk: {
            const priority = attribute(element, "fetchpriority") orelse break :blk .auto;
            if (std.ascii.eqlIgnoreCase(priority, "high")) break :blk .high;
            if (std.ascii.eqlIgnoreCase(priority, "low")) break :blk .low;
            break :blk .auto;
        },
        .sheet_may_be_at_hand = !is_again,
    };
    switch (kind) {
        .none => {},
        .prefetch => internal.load = style_sheet_loading.startPrefetch(element, options),
        .icon => {
            // HTML §4.6.8.9 icon selection and default /favicon.ico fetching
            // run post-load (and on coalesced post-load mutations) via
            // html.icon_loading rather than eagerly on parse.
        },
        .stylesheet => {
            // 4.2.4.2: "If the UA does not support the given MIME type for
            // the given link relationship, then the UA should not fetch and
            // process the linked resource."
            if (!supportedType(attribute(element, "type"))) return;
            // The linked resource fetch setup steps, step 1: "If el's
            // disabled attribute is set, then return false."
            if (attribute(element, "disabled") != null) return;
            internal.load = style_sheet_loading.startLink(element, options, parserSheetEnabled(internal, document));
        },
        .modulepreload => {
            // Step 2: "Let destination be the current state of el's as
            // attribute (a destination), or "script" if it is in no state."
            const destination = asDestination(attribute(element, "as")) orelse .script;
            // Modulepreload steps 9-10: only an absent integrity attribute
            // takes the import map's metadata for the resolved URL.
            var module_options = options;
            if (attribute(element, "integrity") == null) {
                const url = HTMLLinkElement.get_href(element) catch return;
                defer element.ctx.allocator.free(url);
                module_options.integrity = dom_module.document_modules.resolveModuleIntegrity(document, url) orelse "";
            }
            internal.load = style_sheet_loading.startModulePreload(element, module_options, destination);
        },
        // For every keyword `as` reflects, as Firefox did (the user's ruling, 2026-11-18; `preloadDestination` says why).
        .preload => internal.load = style_sheet_loading.startPreload(element, options, preload.?.destination),
    }
}

/// What the element's preload asks for in `document`'s environment: steps 1 to 5 of the link type's own, and "preload", steps 1 and 2.
fn wantedPreload(element: *runtime.Instance, document: *runtime.Instance) ?link_preload.Wanted {
    const said: link_preload.Said = .{
        .href = attribute(element, "href"),
        .as = attribute(element, "as"),
        .type = attribute(element, "type"),
        .media = attribute(element, "media"),
        .imagesrcset = attribute(element, "imagesrcset"),
        .imagesizes = attribute(element, "imagesizes"),
    };
    return link_preload.wanted(element.ctx.allocator, &said, if (said.asksEnvironment()) dom_module.style.hooks.mediaValues(document) else .{});
}

/// The steps of "preconnect" and "dns-prefetch" to fetch and process the linked resource, for an element that is browsing-context connected: they fetch
/// nothing, so they leave alone what the element's other link types have loaded.
fn followHint(element: *runtime.Instance) void {
    const hint = link_types.hintOf(attribute(element, "rel")) orelse return;
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    if ((interfaces.Document.get_defaultView(document) catch null) == null) return;
    const href = attribute(element, "href") orelse return;
    if (href.len == 0) return;
    const allocator = element.ctx.allocator;
    const url = (dom_module.encoding_parse.encodingParseAndSerializeWithAllocator(allocator, document, href) catch return) orelse return;
    defer allocator.free(url);
    link_hints.follow(document, hint, url, script_request.corsSettingFromAttribute(attribute(element, "crossorigin")), &.{});
}

/// The external resource link the element's rel creates, of those this
/// engine fetches: a stylesheet link, else a preload link, else a
/// modulepreload link, else a prefetch, else an icon. (Two at once - `rel="preload stylesheet"` - is
/// fetched as the first of those.)
fn linkType(element: *runtime.Instance) LinkType {
    return relLinkType(attribute(element, "rel"));
}

/// The attributes are the parser token's, before connection starts a load.
fn createdByParser(element: *runtime.Instance) void {
    const internal = getInternal(element) orelse return;
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    internal.parser_document = document;
    internal.parser_document_generation = runtime.SlabAllocator.generationOf(document);
    internal.enabled_at_creation = linkType(element) == .stylesheet and
        attribute(element, "href") != null and attribute(element, "href").?.len != 0 and
        attribute(element, "disabled") == null and !isAlternate(element, internal);
}

/// The element was created by its node document's parser: a stylesheet
/// link is then implicitly potentially render-blocking (HTML 4.6.7.23).
fn parserCreated(internal: *const InternalState, element: *runtime.Instance) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return false;
    return internal.parser_document == document and
        runtime.SlabAllocator.generationOf(document) == internal.parser_document_generation;
}

fn parserSheetEnabled(internal: *const InternalState, document: *runtime.Instance) bool {
    return internal.enabled_at_creation and internal.parser_document == document and
        runtime.SlabAllocator.generationOf(document) == internal.parser_document_generation;
}

fn isAlternate(element: *runtime.Instance, internal: *const InternalState) bool {
    const rel = attribute(element, "rel") orelse return false;
    const title = attribute(element, "title") orelse return false;
    return title.len != 0 and hasToken(rel, "alternate") and !internal.explicitly_enabled;
}

/// The link types and `as`/`type` rules, shared with the speculative HTML
/// parser (html.link_types).
const link_types = @import("html").link_types;
const link_hints = @import("html").link_hints;
const link_preload = @import("html").link_preload;
const script_request = @import("html").script_request;
const LinkType = link_types.LinkType;
const Destination = link_types.Destination;
const asDestination = link_types.asDestination;
const preloadDestination = link_types.preloadDestination;
const typeMatches = link_types.typeMatches;
const hasToken = link_types.hasToken;
const supportedType = link_types.supportedType;
const keywordIs = link_types.keywordIs;
const relLinkType = link_types.relLinkType;
const potential_destinations = link_types.potential_destinations;

/// A referrerpolicy attribute's state: a referrer policy keyword, ASCII
/// case-insensitively, else the empty string.
fn referrerPolicyState(value: ?[]const u8) ReferrerPolicy {
    const v = value orelse return .empty;
    inline for (@typeInfo(ReferrerPolicy).@"enum".field_names, @typeInfo(ReferrerPolicy).@"enum".field_values) |field_name, field_value| {
        if (field_value != @backingInt(ReferrerPolicy.empty) and keywordIs(field_name, v)) {
            return @field(ReferrerPolicy, field_name);
        }
    }
    return .empty;
}

const ReferrerPolicy = @import("fetch").internal.ReferrerPolicy;

const referrer_policies = [_][]const u8{
    "no-referrer",                     "no-referrer-when-downgrade", "same-origin",
    "origin",                          "strict-origin",              "origin-when-cross-origin",
    "strict-origin-when-cross-origin", "unsafe-url",
};

/// `element`'s attribute `name` in no namespace, or null. BORROWED: the
/// attribute's value, until the attribute changes.
fn attribute(element: *runtime.Instance, comptime name: []const u8) ?[]const u8 {
    const value = (interfaces.Element.call_getAttributeNS(element, null, runtime.DOMString.initInterned(name)) catch null) orelse return null;
    return value.asSlice();
}

fn eqlOptional(a: ?[]const u8, b: ?[]const u8) bool {
    if (a == null or b == null) return a == null and b == null;
    return std.mem.eql(u8, a.?, b.?);
}

/// The attributes `attributeChangeSteps` is for (dom.attribute_change_steps.TypeSteps).
const Stepped = enum { rel, disabled, href, crossorigin, as, type, blocking, media, sizes, referrerpolicy, fetchpriority };

/// Whether a change is the element's own affair (dom.attribute_change_steps TypeSteps.quiet): a link that is in no document fetches nothing, and
/// is no document's icon, sheet or expect link.
fn changesQuietly(instance: *runtime.Instance, _: Stepped) bool {
    return !(instance_bridge.getNodeBase(instance) orelse return false).is_connected;
}

/// The attribute changes that are appropriate times to fetch and process
/// the element's link, for an element that is browsing-context connected
/// (`fetchAndProcess` checks): its href changing; its rel coming to create a
/// stylesheet or preload link, or ceasing to; its crossorigin or disabled
/// attribute set, changed or removed; its as attribute changing (a
/// preload's destination); its type changing between one that allows a
/// fetch and one that does not. Setting an attribute to the value it has is
/// no change: a load or error handler that writes `link.href = link.href`
/// fetches nothing again (Chromium issue 41436016).
fn attributeChangeSteps(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    // An SVG or other element named "link" is not this element.
    if (!isLink(element)) return;
    if (eqlOptional(old_value, value)) return;
    // Explicitly enabled (HTML 4.2.4).
    if (name == .disabled and old_value != null and value == null) (getInternal(element) orelse return).explicitly_enabled = true;
    switch (name) {
        // The appropriate times of "preconnect" (4.6.8.18), beside a rel that comes to ask for it.
        .href, .crossorigin => followHint(element),
        .rel => if (link_types.hintOf(old_value) != link_types.hintOf(value)) followHint(element),
        else => {},
    }
    // One in no document fetches nothing and is no icon, and with no state it has no load and no sheet and blocks nothing: there is nothing else
    // to do for the attributes that a page gives a link before it puts it in, and no word of theirs to look for.
    if (Own.get(element) == null and changesQuietly(element, name)) return;
    // The expect link type: a change to href, media, rel or blocking
    // processes the link once the change is made (`expectAttributeChanged`).
    // A rel that drops "expect" unblocks first, before a stylesheet link it
    // now creates starts its own blocking load.
    defer expectAttributeChanged(element, name);
    defer notifyIconAttributeChange(element, name, old_value, value);
    if (name == .rel and !hasToken(value orelse "", "expect")) unblockExpect(element);
    const refetch = switch (name) {
        .href, .crossorigin, .disabled, .as => true,
        .rel => relLinkType(old_value) != relLinkType(value) or
            (old_value != null and value != null and hasToken(old_value.?, "alternate") != hasToken(value.?, "alternate")),
        .type => typeAllows(element, old_value) != typeAllows(element, value),
        // A preload that was not obtained for its media is, once the attribute's new value matches.
        .media => linkType(element) == .preload and mediaAllows(element, old_value) != mediaAllows(element, value),
        .blocking, .sizes, .referrerpolicy, .fetchpriority => false,
    };
    if (!refetch) {
        // HTML 3.1.6: "Whenever a render-blocking element el ... el's
        // blocking attribute's value is changed so that el is no longer
        // potentially render-blocking, then unblock rendering on el."
        // Only a stylesheet link is implicitly potentially render-blocking
        // (4.6.7.23); a parser-made expect link is not (tests
        // element-render-blocking-005 and -016).
        if (name == .blocking and !style_sheet_loading.potentiallyRenderBlocking(element, parserCreated(stateOf(element), element) and linkType(element) == .stylesheet)) {
            dom_module.document_rendering.unblock(element);
        }
        if (name == .media) {
            // The associated CSS style sheet's media follows the attribute.
            const internal = stateOf(element);
            if (internal.sheet) |record| {
                record.setMedia(value orelse "") catch {};
                if (internal.sheet_document) |document| dom_module.style.sheetFlagsChanged(document, record);
            }
            if (interfaces.Node.get_ownerDocument(element) catch null) |document| style_sheet_loading.queueBlockingMayHaveEnded(document);
        }
        return;
    }
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    fetchAndProcess(element);
}

fn notifyIconAttributeChange(element: *runtime.Instance, name: Stepped, old_value: ?[]const u8, value: ?[]const u8) void {
    switch (name) {
        .rel, .href, .type, .media, .sizes, .crossorigin, .referrerpolicy, .fetchpriority => {},
        .disabled, .as, .blocking => return,
    }
    if (!(interfaces.Node.get_isConnected(element) catch false)) return;
    const is_rel = name == .rel;
    const now_icon = if (is_rel)
        hasToken(value orelse "", "icon")
    else
        hasToken(attribute(element, "rel") orelse "", "icon");
    const was_icon = is_rel and hasToken(old_value orelse "", "icon");
    if (now_icon or was_icon) notifyIconLinkChanged(element);
}

fn notifyIconLinkChanged(element: *runtime.Instance) void {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    icon_loading.onLinkChanged(document);
}

/// Whether a type attribute of `type_attr` lets the element's link be
/// fetched.
fn typeAllows(element: *runtime.Instance, type_attr: ?[]const u8) bool {
    return switch (linkType(element)) {
        .none, .modulepreload, .prefetch => true,
        .stylesheet => supportedType(type_attr),
        .icon => typeMatches(type_attr, .image),
        .preload => link_preload.typeMatches(element.ctx.allocator, type_attr, preloadDestination(attribute(element, "as")) orelse return true),
    };
}

/// Whether a media attribute with the value `text` matches the environment of the element's document.
fn mediaAllows(element: *runtime.Instance, text: ?[]const u8) bool {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return true;
    return link_preload.matchesMedia(element.ctx.allocator, text, dom_module.style.hooks.mediaValues(document));
}

/// The element becomes connected: an appropriate time to fetch and process
/// its stylesheet link. Called for every node inserted.
fn insertionSteps(node: *NodeBase) bool {
    if (node.node_type != 1 or !node.is_connected) return false;
    const instance = linkOf(node) orelse return false;
    fetchAndProcess(instance);
    followHint(instance);
    // 4.6.8.6: "an expect internal resource link has been created on el and
    // el becomes browsing-context connected".
    processExpect(instance);
    if (hasToken(attribute(instance, "rel") orelse "", "icon")) notifyIconLinkChanged(instance);
    return true;
}

/// The element is no longer connected: it no longer creates a link that
/// contributes to the styling processing model, and its load ends. Called
/// for every node removed.
fn removingSteps(node: *NodeBase, old_parent: ?*NodeBase) bool {
    _ = old_parent;
    if (node.node_type != 1) return false;
    const instance = linkOf(node) orelse return false;
    if (hasToken(attribute(instance, "rel") orelse "", "icon")) notifyIconLinkChanged(instance);
    // HTML 3.1.6: a render-blocking element that becomes browsing-context
    // disconnected is unblocked - as an expect link here; a stylesheet
    // link's load, cancelled below, unblocks its own.
    unblockExpect(instance);
    // No longer connected: the link no longer contributes to styling, and
    // its sheet goes.
    const internal = Own.get(instance) orelse return true;
    removeSheet(internal);
    if (internal.load.isNone()) return true;
    const load = internal.load;
    internal.load = .none;
    style_sheet_loading.cancel(instance, load);
    return true;
}

/// Whether the element creates a stylesheet link that contributes to the
/// styling processing model: connected, rel stylesheet, a supported type,
/// an href, and no disabled attribute.
fn createsStyleSheetLink(element: *runtime.Instance) bool {
    if (!(interfaces.Node.get_isConnected(element) catch false)) return false;
    if (linkType(element) != .stylesheet) return false;
    if (!supportedType(attribute(element, "type"))) return false;
    if (attribute(element, "disabled") != null) return false;
    const href = attribute(element, "href") orelse return false;
    return href.len != 0;
}

/// dom.style's `link_sheet_arrived`: the stylesheet link type's "process
/// the linked resource" steps 2-4 for a resource that succeeded. Nothing is
/// done where the element is no style sheet's link any more. Else the sheet
/// that it had goes, and it gets a new
/// one - type text/css, location the response's URL, owner
/// node el, media its media attribute, title its title attribute (in a
/// document tree), the alternate flag for an alternative style sheet that
/// is not explicitly enabled, the origin-clean flag for a CORS-same-origin
/// response.
fn sheetArrived(element: *runtime.Instance, arrived: *const dom_module.style.hooks.Arrived) void {
    const internal = getInternal(element) orelse return;
    if (!createsStyleSheetLink(element)) return;
    removeSheet(internal);
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    var root = instance_bridge.getNodeBase(element);
    while (root) |r| : (root = r.parent_node) if (r.parent_node == null) break;
    const in_document_tree = if (root) |r| r.node_type == NodeBase.DOCUMENT_NODE else false;
    var options = arrived.options();
    options.owner_node = element;
    options.title = if (in_document_tree) attribute(element, "title") orelse "" else "";
    options.alternate = isAlternate(element, internal);
    options.media = attribute(element, "media") orelse "";
    options.mode = .{ .quirks = dom_module.document_internals.getMode(document) == .quirks };
    const engine = dom_module.style.engine.engineOf(document);
    // (A sheet that another link of the document fetched as well is read once: GitHub #1129.)
    const made = if (engine) |its| its.sheetOfText(element.ctx.allocator, arrived.text, options) else dom_module.style.SheetRecord.create(element.ctx.allocator, arrived.text, options);
    const record = made catch |err| {
        log.warn("link style sheet not created: {}", .{err});
        return;
    };
    internal.sheet = record;
    internal.sheet_document = document;
    internal.sheet_document_generation = runtime.SlabAllocator.generationOf(document);
    if (arrived.resource) |resource| {
        internal.sheet_resource = resource.retain();
        dom_module.document_resources.sheetCame(document, resource);
    }
    if (engine) |its| its.addOwner(document, record) catch {};
}

/// CSSOM "remove a CSS style sheet" of the element's sheet, if it has one.
fn removeSheet(internal: *InternalState) void {
    const record = internal.sheet orelse return;
    internal.sheet = null;
    const live = if (internal.sheet_document) |document| (if (runtime.SlabAllocator.generationOf(document) == internal.sheet_document_generation) document else null) else null;
    if (live) |document| if (dom_module.style.engine.engineOf(document)) |engine| engine.removeOwner(document, record);
    internal.sheet_document = null;
    if (internal.sheet_resource) |resource| {
        internal.sheet_resource = null;
        dom_module.document_resources.sheetWent(live, resource);
        resource.release();
    }
    // CSSOM "remove a CSS style sheet" step 2: its owner node goes. Script
    // may still hold the sheet's object, and that the sheet.
    record.detach();
    record.unref();
}

/// dom.style's `link_sheet_of`.
fn sheetOf(element: *runtime.Instance) ?*dom_module.style.SheetRecord {
    return stateOf(element).sheet;
}

// ============================================================================
// The expect link type (HTML 4.6.8.6)
// ============================================================================

/// The expect link type's conditions for processing, after an attribute
/// change: "an expect internal resource link is created on el that is
/// already browsing-context connected" (rel gains "expect"), and an expect
/// link's href or media "is set, changed, or removed". Two more the spec
/// does not list, as Chrome and Safari do (golden rule 2; Firefox ships no
/// expect link type): the blocking attribute changing re-processes - gaining
/// `render` blocks (Blink HTMLLinkElement::HandleExpectBlockingChanges,
/// WebKit's blockingAttr case; element-render-blocking-006) - and rel losing
/// "expect" unblocks (Blink RemoveExpectRenderBlockingLink on a rel change;
/// -010, -020).
fn expectAttributeChanged(element: *runtime.Instance, name: Stepped) void {
    switch (name) {
        .href, .media, .rel, .blocking => processExpect(element),
        else => {},
    }
}

/// Process the element's expect link if it has one or had one: rel
/// contains "expect", or the element is one of its document's expect links.
fn processExpect(element: *runtime.Instance) void {
    if (hasToken(attribute(element, "rel") orelse "", "expect")) return processInternalResourceLink(element, null);
    unblockExpect(element);
}

/// dom.document_rendering's "process internal resource links": process
/// `link`, an expect link of the set, for `candidate`'s change.
fn processFromSet(link: *runtime.Instance, candidate: ?*runtime.Instance) void {
    if (!isLink(link)) return;
    processInternalResourceLink(link, candidate);
}

/// "Unblock rendering" on the element as an expect link: a membership its
/// stylesheet load holds is that load's to end.
fn unblockExpect(element: *runtime.Instance) void {
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    if (dom_module.document_rendering.isExpectLink(document, element)) dom_module.document_rendering.remove(document, element);
}

/// HTML "process internal resource link" given the link element `element`.
/// With a `candidate` - the element whose pop, insertion, id or name change
/// caused this - a link whose fragment `candidate` cannot indicate keeps its
/// result, as in WebKit (HTMLLinkElement::processInternalResourceLink's
/// element path) and Blink (pending links keyed by ID).
///
/// Golden rule 2 (Chrome and Safari; Firefox ships no expect link type): a
/// URL whose fragment is null or empty unblocks, where step 4 would select
/// nothing or the top of the document and step 5 would block - Blink's
/// ParseSameDocumentIdFromHref yields no ID and adds no pending link, WebKit
/// unblocks an empty href (element-render-blocking-013 and -023).
fn processInternalResourceLink(element: *runtime.Instance, candidate: ?*runtime.Instance) void {
    const allocator = element.ctx.allocator;
    // Step 1: "Let doc be el's node document."
    const document = (interfaces.Node.get_ownerDocument(element) catch null) orelse return;
    // Step 2: "Let url be the result of encoding-parsing a URL given el's
    // href attribute's value, relative to doc."
    const href = attribute(element, "href") orelse "";
    // Before parsing - which reads the document base URL, a walk of the
    // document for its base element - a candidate whose ID or name is not
    // the href's fragment as written changes nothing (measured: an expect
    // link pending through a 3,000-row parse cost 45x without this).
    if (candidate) |changed| if (!mayIndicateRaw(changed, href)) return;
    const url = (dom_module.encoding_parse.encodingParseAndSerialize(element, href) catch return) orelse return unblockExpect(element);
    defer allocator.free(url);
    // Step 3: "If this fails, or if url does not equal doc's URL with
    // exclude fragments set to true, then unblock rendering on el and
    // return."
    const document_url = interfaces.Document.get_URL(document) catch return;
    defer document.ctx.allocator.free(document_url);
    if (!std.mem.eql(u8, withoutFragment(url), withoutFragment(document_url))) return unblockExpect(element);
    const fragment = fragmentOf(url) orelse return unblockExpect(element);
    if (fragment.len == 0) return unblockExpect(element);
    if (candidate) |changed| if (!mayIndicate(changed, fragment)) return;
    // Step 4: "Let indicatedElement be the result of selecting the indicated
    // part given doc and url" (its step 1 is step 3 above).
    const indicated = dom_module.fragment_scroll.selectTheIndicatedPart(document, fragment);
    // Steps 5-6.
    if (blocksRendering(element, document, indicated)) {
        // Its document names it from here on, so it has a state, with which it goes from there at its end (`deinitOwn`).
        if (getInternal(element) == null) return;
        dom_module.document_rendering.blockExpectLink(element) catch {};
    } else {
        unblockExpect(element);
    }
}

/// Step 5's conditions, all of which make the element block rendering.
fn blocksRendering(element: *runtime.Instance, document: *runtime.Instance, indicated: dom_module.fragment_scroll.IndicatedPart) bool {
    // "doc's current document readiness is "loading"".
    if ((interfaces.Document.get_readyState(document) catch return false) != ._loading_) return false;
    // "el creates an internal resource link" and "el's rel attribute
    // contains expect": the expect link type is the internal resource link.
    if (!hasToken(attribute(element, "rel") orelse "", "expect")) return false;
    // "el is browsing-context connected".
    if (!(interfaces.Node.get_isConnected(element) catch false)) return false;
    if ((interfaces.Document.get_defaultView(document) catch null) == null) return false;
    // "el is potentially render-blocking": its blocking attribute has
    // `render` (an expect link is never implicitly so).
    if (!dom_module.document_rendering.hasRenderToken(attribute(element, "blocking") orelse "")) return false;
    // "el's media attribute matches the environment".
    if (!mediaMatches(element, document)) return false;
    // "indicatedElement is not an element, or is on a stack of open
    // elements of an HTML parser whose associated Document is doc".
    return switch (indicated) {
        .element => |target| dom_module.document_rendering.onParserStack(document, target),
        .none, .top_of_the_document, .text => true,
    };
}

/// Whether the media attribute's value matches `document`'s environment
/// (Media Queries 5; absent or empty matches).
fn mediaMatches(element: *runtime.Instance, document: *runtime.Instance) bool {
    const text = attribute(element, "media") orelse return true;
    const values = dom_module.style.hooks.mediaValues(document);
    return @import("css").media_queries.MediaQueryList.matchesQuery(element.ctx.allocator, text, &values) catch true;
}

/// Whether `candidate` may be what `fragment` indicates: its ID, or an HTML
/// `a` element's name, is the fragment. A fragment with a percent sign may
/// match in its decoded form ("select the indicated part" steps 6-9), which
/// the full processing checks.
fn mayIndicate(candidate: *runtime.Instance, fragment: []const u8) bool {
    if (std.mem.indexOfScalar(u8, fragment, '%') != null) return true;
    const data = dom_module.element_data.of(candidate) orelse return false;
    if (std.mem.eql(u8, data.idValue(), fragment)) return true;
    if (!std.mem.eql(u8, data.localName(), "a")) return false;
    if (!std.mem.eql(u8, data.namespaceSlice() orelse return false, html_namespace)) return false;
    const name = data.findAttribute(null, "name") orelse return false;
    return std.mem.eql(u8, name.value, fragment);
}

/// `mayIndicate` on the fragment of `href` as written, before it is
/// parsed. When the fragment holds what the URL parser would change - a
/// percent sign, white space or a control, a character the fragment
/// percent-encode set encodes, non-ASCII - only the parsed URL can tell,
/// so the candidate may match.
fn mayIndicateRaw(candidate: *runtime.Instance, href: []const u8) bool {
    const hash = std.mem.indexOfScalar(u8, href, '#') orelse return false;
    const raw = href[hash + 1 ..];
    for (raw) |byte| switch (byte) {
        0...0x20, '"', '<', '>', '`', 0x7F...0xFF, '%' => return true,
        else => {},
    };
    return mayIndicate(candidate, raw);
}

/// A serialized URL without its fragment.
fn withoutFragment(url: []const u8) []const u8 {
    return url[0 .. std.mem.indexOfScalar(u8, url, '#') orelse url.len];
}

/// A serialized URL's fragment, or null when it has none.
fn fragmentOf(url: []const u8) ?[]const u8 {
    const hash = std.mem.indexOfScalar(u8, url, '#') orelse return null;
    return url[hash + 1 ..];
}

/// The HTML insertion steps, step 3: "If insertedNode is an Element that is
/// not on the stack of open elements of an HTML parser, then process
/// internal resource links given insertedNode's node document." An element
/// the parser inserts counts as on its stack (DocumentParser
/// .isOnStackOfOpenElements): it unblocks when the parser pops it.
fn htmlInsertionSteps(node: *NodeBase) bool {
    if (node.node_type != 1 or !node.is_connected) return false;
    const ptr = instance_bridge.getInstance(node) orelse return false;
    const element: *runtime.Instance = @ptrCast(@alignCast(ptr));
    // Every connected element of a document that has had an expect link passes here
    // (NodeBase.DocumentBits.expect_links_seen): its node document from its own
    // word, not the ownerDocument getter through the generated interface
    // (about 150 instructions an insertion; lane ins653 D7). A document freed
    // under the element reads as none, as the getter's error did.
    const document = node.documentInstance() orelse return false;
    if (!node.documentIsLive()) return false;
    if (!dom_module.document_rendering.hasExpectLinks(document)) return false;
    if (!dom_module.document_rendering.canBeIndicated(element)) return false;
    if (dom_module.document_rendering.onParserStack(document, element)) return false;
    dom_module.document_rendering.processInternalResourceLinks(document, element);
    return true;
}

/// The attribute change steps 4.6.8.6 gives every element, so that expect
/// links respond to dynamic id and name changes.
fn indicatorAttributeChanged(element: *runtime.Instance, local_name: []const u8, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
    _ = old_value;
    _ = value;
    // Step 1: "If namespace is not null, then return."
    if (namespace != null) return;
    // Every id and name change of every HTML element asks: the node document
    // from the node's own word, not the ownerDocument getter.
    const node_document = dom_module.node_base.ofState(element.state).getNodeDocument() orelse return;
    // No expect link ever joined the document's render-blocking set.
    if (!node_document.documentBits().expect_links_seen) return;
    const document = node_document.registeredInstance() orelse return;
    if (!dom_module.document_rendering.hasExpectLinks(document)) return;
    if (!dom_module.document_rendering.canBeIndicated(element)) return;
    // Step 2: "If element is in a stack of open elements of an HTML parser,
    // then return."
    if (dom_module.document_rendering.onParserStack(document, element)) return;
    // Step 3: localName is id, or name on an a element (the hook installs
    // name for HTML elements; the candidate check reads the a element's).
    _ = local_name;
    dom_module.document_rendering.processInternalResourceLinks(document, element);
}

/// The link element `node` is, if it is one: a brand check on its instance,
/// not its node name (which is "" for most elements).
fn linkOf(node: *NodeBase) ?*runtime.Instance {
    const ptr = instance_bridge.getInstance(node) orelse return null;
    const instance: *runtime.Instance = @ptrCast(@alignCast(ptr));
    return if (isLink(instance)) instance else null;
}

// ============================================================================
// Attributes limited to only known values
// ============================================================================

/// Getter for crossOrigin: reflects the crossorigin content attribute,
/// limited to only known values - null when absent, "use-credentials", or
/// "anonymous" for any other value (its invalid value default).
pub fn get_crossOrigin(instance: *runtime.Instance) anyerror!?runtime.DOMString {
    const value = attribute(instance, "crossorigin") orelse return null;
    if (std.ascii.eqlIgnoreCase(value, "use-credentials")) return runtime.DOMString.initInterned("use-credentials");
    return runtime.DOMString.initInterned("anonymous");
}

/// Getter for as: reflects the as content attribute, limited to only known
/// values - the potential destinations; "" when absent or invalid.
pub fn get_as(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return knownValue(attribute(instance, "as"), &potential_destinations, "");
}

/// Getter for referrerPolicy: reflects the referrerpolicy content attribute,
/// limited to only known values; "" when absent or invalid.
pub fn get_referrerPolicy(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return knownValue(attribute(instance, "referrerpolicy"), &referrer_policies, "");
}

/// Getter for fetchPriority: reflects the fetchpriority content attribute,
/// limited to only known values; "auto" when absent or invalid.
pub fn get_fetchPriority(instance: *runtime.Instance) anyerror!runtime.DOMString {
    return knownValue(attribute(instance, "fetchpriority"), &.{ "high", "low", "auto" }, "auto");
}

/// Setter for crossOrigin: null removes the content attribute; any other
/// value sets it.
pub fn set_crossOrigin(instance: *runtime.Instance, value: ?runtime.DOMString) anyerror!void {
    if (value) |v| {
        try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("crossorigin"), .{ .domstring = v });
    } else {
        try interfaces.Element.call_removeAttribute(instance, runtime.DOMString.initInterned("crossorigin"));
    }
}

/// Setter for as: sets the content attribute.
pub fn set_as(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("as"), .{ .domstring = value });
}

/// Setter for referrerPolicy: sets the content attribute.
pub fn set_referrerPolicy(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("referrerpolicy"), .{ .domstring = value });
}

/// Setter for fetchPriority: sets the content attribute.
pub fn set_fetchPriority(instance: *runtime.Instance, value: runtime.DOMString) anyerror!void {
    try interfaces.Element.call_setAttribute(instance, runtime.DOMString.initInterned("fetchpriority"), .{ .domstring = value });
}

/// An enumerated attribute's state as the keyword it is, ASCII
/// case-insensitively; `default` when absent or not a keyword.
fn knownValue(value: ?[]const u8, keywords: []const []const u8, default: []const u8) runtime.DOMString {
    if (value) |v| {
        for (keywords) |keyword| {
            if (std.ascii.eqlIgnoreCase(v, keyword)) return runtime.DOMString.initInterned(keyword);
        }
    }
    return runtime.DOMString.initInterned(default);
}
