//! What the style engine reaches through its owners: the Document's engine
//! and media environment, an Element's style state, and the style sheet a
//! style or link element owns. Each owner installs its part once, at process
//! start, from its installHooks (docs/instances.md); none of them is named
//! here (AGENTS.md "The impls boundary").
//!
//! lint-impls: hook for Document, ShadowRoot, Element, HTMLStyleElement, SVGStyleElement, HTMLLinkElement, ProcessingInstruction, MediaQueryList, StyleSheet, CSSRule
//! lint-impls: hook for FontFace, FontFaceSet, HTMLInputElement, HTMLTextAreaElement
//! lint-impls: hook for CSSStyleValue, StylePropertyMapReadOnly

const std = @import("std");
const runtime = @import("runtime");
const css = @import("css");
const platform = @import("platform");
const process_start = @import("../process_start.zig");
const engine_mod = @import("engine.zig");
const element_style = @import("element_style.zig");
const sheet = @import("sheet.zig");
const adopted = @import("adopted.zig");
const Hook = @import("../hook.zig").Hook;

pub const Hooks = struct {
    /// Document: its engine (its state embeds it).
    engine_of: ?*const fn (document: *runtime.Instance) ?*engine_mod.StyleEngine = null,
    /// Document: the media environment its elements are styled in (the
    /// viewport its window reports, the platform's preferences, scripting).
    media_values: ?*const fn (document: *runtime.Instance) css.media_queries.MediaValues = null,
    /// Document: where a style read finds what it reads outside its engine
    /// and its document, and those values now - for the active document of
    /// a navigable; null for every other.
    read_environment: ?*const fn (document: *runtime.Instance) ?@import("read_environment.zig").ReadEnvironment = null,
    /// CSS Environment Variables 1: the revision of the document's
    /// environment variables, which moves whenever one changes (Codex row
    /// 121's environment_variables.revision). Unset: 0, which never
    /// invalidates.
    environment_revision: ?*const fn (document: *runtime.Instance) u64 = null,
    /// HTML's document-to-platform environment value and revision lookup.
    environment_provider: ?@import("environment_variables.zig").Hooks = null,
    /// HTML's: a laid-out document's change, told to the platform's layout
    /// (protocol 6.9 invalidateLayout; dom.layout_source.changed; GitHub
    /// #547). `child`: the node an `.inserted` or `.removed` change names
    /// (null for one that makes no box, and for every other reason; #584).
    /// The layout's answer: whether it reads the node's child list, or the
    /// Text's data, again before it answers anything from it (#1125).
    layout_changed: ?*const fn (document: *runtime.Instance, node: *runtime.Instance, reason: @import("platform").InvalidationReason, child: ?*runtime.Instance) bool = null,
    /// The same of one box, which a pseudo-element has (dom.layout_source.pseudoChanged).
    layout_box_changed: ?*const fn (document: *runtime.Instance, box: @import("platform").LayoutNode, reason: @import("platform").InvalidationReason) void = null,
    /// HTML's: what the font is like that the document's layout measures the
    /// text of a family with (platform.textMetrics; font_figures.zig).
    text_metrics: ?*const fn (document: *runtime.Instance, family: []const u8, generic: platform.LayoutGenericFamily, request: platform.FontRequest) ?platform.FontMetrics = null,
    /// HTML's: what the styles that ask how large a container is ask of the
    /// layout of their document (container_sizes.zig).
    layout_of: ?*const fn (document: *runtime.Instance, question: LayoutQuestion) bool = null,
    /// What the lines of an element or a text end with that no text has (html.layout_reads `lineEnds`).
    line_ends: ?*const fn (node: *runtime.Instance) platform.LineEnds = null,
    /// Which layout of the document says how it is now; 0 where none does yet.
    layout_number: ?*const fn (document: *runtime.Instance) u32 = null,
    /// Element: the slot its style state lives in (its state holds it).
    element_style_slot: ?*const fn (element: *runtime.Instance) ?*?*element_style.ElementStyle = null,
    /// Element: how far that slot is from the Node.State nested in the same
    /// State, wrapping - the same in every element type
    /// (dom.element_data.Implementation.node_state_offset says why).
    element_style_offset: ?usize = null,
    /// Control owners remember their first style state without a lookup on
    /// each later value write. Each callback rejects other receiver types.
    input_style_state_created: ?*const fn (element: *runtime.Instance) void = null,
    textarea_style_state_created: ?*const fn (element: *runtime.Instance) void = null,
    /// A style element: the CSS style sheet associated with it, if any.
    style_sheet_of: ?*const fn (element: *runtime.Instance) ?*sheet.SheetRecord = null,
    /// An SVG style element (SVG 2 15.3): likewise.
    svg_style_sheet_of: ?*const fn (element: *runtime.Instance) ?*sheet.SheetRecord = null,
    /// A link element: likewise.
    link_sheet_of: ?*const fn (element: *runtime.Instance) ?*sheet.SheetRecord = null,
    /// A link element: its style sheet's resource arrived (HTML "process
    /// the linked resource" for the stylesheet link type), `text` decoded,
    /// at `url`: it creates its CSS style sheet.
    link_sheet_arrived: ?*const fn (element: *runtime.Instance, arrived: *const Arrived) void = null,
    /// CSSOM 6.3.4: an xml-stylesheet processing instruction's sheet.
    pi_sheet_of: ?*const fn (owner: *runtime.Instance) ?*sheet.SheetRecord = null,
    pi_sheet_arrived: ?*const fn (owner: *runtime.Instance, arrived: *const Arrived) void = null,
    /// MediaQueryList: CSSOM View 4.2's substep for one list - fire
    /// `change` at it if its matches state changed since the last report.
    report_media_query_list: ?*const fn (list: *runtime.Instance) void = null,
    /// StyleSheet: the CSS style sheet a StyleSheet object is over.
    sheet_record_of: ?*const fn (object: *runtime.Instance) ?*sheet.SheetRecord = null,
    /// CSSRule: the CSS rule a CSSRule object is over.
    css_rule_of: ?*const fn (object: *runtime.Instance) ?*sheet.Rule = null,
    /// Document: what its style engine reads of its sheets before one of them
    /// changes (engine.zig `sheetAboutToChange`). A hook, so that the tests of the
    /// sheets' own code need no engine.
    sheet_about_to_change: ?*const fn (record: *sheet.SheetRecord) void = null,
    /// Document: its @font-feature-values and @font-palette-values rules (engine.zig `visitFeatureValues`),
    /// which a page's fonts ask for. A hook for the same reason.
    visit_feature_values: ?*const fn (document: *runtime.Instance, context: *anyopaque, visit: *const fn (context: *anyopaque, rule: *sheet.Rule, layer: u16) void) anyerror!void = null,
    /// CSSStyleValue owns its immutable native reification and property identity.
    style_value_of: ?*const fn (object: *runtime.Instance) ?*@import("typed_om.zig").NativeValue = null,
    /// StylePropertyMapReadOnly owns the live source shared with its subclass.
    property_map_of: ?*const fn (object: *runtime.Instance) ?*@import("typed_om.zig").PropertyMap = null,
    /// Document, ShadowRoot: the view of its adoptedStyleSheets each keeps.
    document_adopted_sheets: ?*const fn (scope: *runtime.Instance) ?*adopted.AdoptedSheets = null,
    shadow_root_adopted_sheets: ?*const fn (scope: *runtime.Instance) ?*adopted.AdoptedSheets = null,
    /// SVG resource owners react to href/crossorigin through one namespace hook.
    svg_image_resource_changed: ?*const fn (element: *runtime.Instance) void = null,
    svg_use_resource_changed: ?*const fn (element: *runtime.Instance) void = null,
    /// UA resource parsing, installed by SVGUseElement; not a script sink.
    svg_parse_resource_document: ?*const fn (document: *runtime.Instance, bytes: []const u8, content_type: []const u8) anyerror!bool = null,
    font_face_of: ?*const fn (face: *runtime.Instance) ?*@import("font_loading.zig").Face = null,
    font_set_of: ?*const fn (set: *runtime.Instance) ?*@import("font_loading.zig").Set = null,
    /// View Transitions 2 §10.4: whether the class list captured for the
    /// view transition name `name` of the transition `originating` (the
    /// document element) is in contains every one of `classes`. Installed
    /// by Document, which holds the active view transition.
    view_transition_classes: ?*const fn (originating: *runtime.Instance, name: []const u8, classes: []const []const u8) bool = null,
    /// View Transitions 1 §3.1: whether the view transition pseudo-element
    /// `pseudo` ("view-transition-new(name)", the style engine's target) of
    /// the active transition `originating` (the document element) is in
    /// has no sibling in the view transition tree. Installed by
    /// ViewTransition beside view_transition_of.
    view_transition_only_child: ?*const fn (originating: *runtime.Instance, pseudo: []const u8) bool = null,
    /// View Transitions 2 9.3: whether the document of `root`, its document element, has an active view transition, and one that has any of `types`. Installed by
    /// ViewTransition.
    in_view_transition: ?*const fn (root: *runtime.Instance, types: ?[]const []const u8) bool = null,
    /// `types`, the ViewTransitionTypeSet of `transition`, tells the transition of each change of it (view_transitions.typesChanged). Installed by
    /// ViewTransitionTypeSet.
    follow_view_transition_types: ?*const fn (types: *runtime.Instance, transition: *runtime.Instance) void = null,
    /// CSS View Transitions 1 §6.2: the model of a ViewTransition object
    /// (dom.view_transitions.Transition). Installed by ViewTransition.
    view_transition_of: ?*const fn (instance: *runtime.Instance) ?*@import("../view_transitions.zig").Transition = null,
    /// CSSOM insertRule() put an @import rule into `record`, at its import
    /// slot `slot` (SheetRecord.import_slots), with the URL `href` as the
    /// rule wrote it: CSS Cascade's "fetch an @import" for it. Installed by
    /// HTMLLinkElement, whose loader fetches every style sheet.
    import_inserted: ?*const fn (record: *sheet.SheetRecord, slot: u32, href: []const u8) void = null,
};

pub const LayoutQuestion = enum {
    /// Whether a renderer lays the document out at all.
    is_made,
    /// Whether what it knows is of the document as it is now.
    is_current,
    /// To make that so: false where nothing lays the document out.
    make_current,
};

// process-wide: immutable function pointers that Document, Element, HTMLStyleElement and HTMLLinkElement install once at process start (crane.Process); each reads only the object it is given, so one serves every Browser and thread
var hooks: Hook(Hooks) = .init(.{});

/// Called by each owner's installHooks, once, at process start; each
/// installs only its own members.
pub fn install(owned: Hooks) void {
    // Read, change, install: an install of what is there writes nothing.
    var next = hooks.get();
    inline for (@typeInfo(Hooks).@"struct".field_names) |field_name| {
        if (@field(owned, field_name)) |f| @field(next, field_name) = f;
    }
    hooks.install(next);
}

/// Tests: the hooks as installed, overridden until the returned guard's
/// `restore()`; meanwhile a test installs into its override (`install`, or
/// an owner's installHooks) and the restore takes that away.
pub fn overrideForTest() Hook(Hooks).Override {
    return hooks.overrideForTest(hooks.get());
}

pub fn engineOf(document: *runtime.Instance) ?*engine_mod.StyleEngine {
    const f = hooks.read().engine_of orelse return null;
    return f(document);
}

pub fn mediaValues(document: *runtime.Instance) css.media_queries.MediaValues {
    const f = hooks.read().media_values orelse return .{};
    return f(document);
}

pub fn readEnvironment(document: *runtime.Instance) ?@import("read_environment.zig").ReadEnvironment {
    const f = hooks.read().read_environment orelse return null;
    return f(document);
}

/// The document's environment revision (0: no provider).
pub fn environmentRevision(document: *runtime.Instance) u64 {
    const f = hooks.read().environment_revision orelse return 0;
    return f(document);
}

pub fn environmentProvider() ?@import("environment_variables.zig").Hooks {
    return hooks.read().environment_provider;
}

/// What tells the platform's layout of a change (null: nothing installed).
pub fn layoutChanged() @FieldType(Hooks, "layout_changed") {
    return hooks.read().layout_changed;
}

/// ... and of one of a box that no node names.
pub fn layoutBoxChanged() @FieldType(Hooks, "layout_box_changed") {
    return hooks.read().layout_box_changed;
}

/// Whether the layout knows a font of the family `name`, one that is installed.
pub fn knowsFamily(document: *runtime.Instance, name: []const u8) bool {
    const f = hooks.read().text_metrics orelse return false;
    return f(document, name, .none, .{}) != null;
}

/// Nothing, before HTML installed its own.
pub fn textMetrics(document: *runtime.Instance, family: []const u8, generic: platform.LayoutGenericFamily, font: css.font_request.View) ?platform.FontMetrics {
    const f = hooks.read().text_metrics orelse return null;
    return f(document, family, generic, .{
        .weight = @intFromFloat(@round(std.math.clamp(font.weight, 1, 1000))),
        .style = switch (font.style) {
            .normal => .normal,
            .italic => .italic,
            .oblique => .oblique,
        },
        .oblique_angle = if (font.style == .oblique) font.style.oblique else 0,
        .stretch = font.stretch_pct,
    });
}

/// No layout, before HTML installed its own.
pub fn layoutOf(document: *runtime.Instance, question: LayoutQuestion) bool {
    const f = hooks.read().layout_of orelse return false;
    return f(document, question);
}

/// None, before HTML installed its own.
pub fn layoutNumber(document: *runtime.Instance) u32 {
    const f = hooks.read().layout_number orelse return 0;
    return f(document);
}

/// Nothing, before HTML installed its own.
pub fn lineEnds(node: *runtime.Instance) platform.LineEnds {
    const f = hooks.read().line_ends orelse return .{};
    return f(node);
}

pub fn elementStyleSlot(element: *runtime.Instance) ?*?*element_style.ElementStyle {
    const f = hooks.read().element_style_slot orelse return null;
    return f(element);
}

/// How far an element's style slot is from its NodeBase, wrapping; null
/// before Element installed it.
pub fn elementStyleOffset() ?usize {
    return (hooks.read().element_style_offset orelse return null) -% @import("../instance_bridge.zig").nodeBaseOffset();
}

/// Called only after the first successful ElementStyle allocation.
pub fn controlStyleStateCreated(element: *runtime.Instance) void {
    if (hooks.read().input_style_state_created) |f| f(element);
    if (hooks.read().textarea_style_state_created) |f| f(element);
}

/// The CSS style sheet `owner` - a style element (HTML's or SVG's) or a link
/// element - is associated
/// with, if any.
pub fn sheetOf(owner: *runtime.Instance) ?*sheet.SheetRecord {
    if (hooks.read().style_sheet_of) |f| if (f(owner)) |record| return record;
    if (hooks.read().svg_style_sheet_of) |f| if (f(owner)) |record| return record;
    if (hooks.read().link_sheet_of) |f| if (f(owner)) |record| return record;
    if (hooks.read().pi_sheet_of) |f| if (f(owner)) |record| return record;
    return null;
}

/// A style sheet that a load fetched. All BORROWED.
pub const Arrived = struct {
    /// The response's characters, decoded.
    text: []const u8,
    /// The response's URL: the sheet's location and its base.
    url: []const u8,
    origin_clean: bool,
    /// What the text was decoded by, and the policy the response names, which
    /// the sheet's own fetches follow (SheetRecord).
    encoding: ?*const css.rules.stylesheet_encoding.Encoding = null,
    referrer_policy: @import("fetch").internal.ReferrerPolicy = .empty,
    /// Of a link's own sheet: what its document has it in (dom.document_resources). BORROWED.
    resource: ?*@import("fetch").internal.document_resources.Entry = null,

    /// What the sheet is made with, but for what its element says of it.
    pub fn options(self: *const Arrived) sheet.SheetRecord.Options {
        return .{ .location = self.url, .base_url = self.url, .origin_clean = self.origin_clean, .encoding = self.encoding, .referrer_policy = self.referrer_policy };
    }
};

pub fn linkSheetArrived(element: *runtime.Instance, arrived: *const Arrived) void {
    if (hooks.read().link_sheet_arrived) |f| f(element, arrived);
    if (hooks.read().pi_sheet_arrived) |f| f(element, arrived);
}

/// The CSS style sheet the StyleSheet object `object` is over; null for an
/// object that is not one.
pub fn sheetRecordOf(object: *runtime.Instance) ?*sheet.SheetRecord {
    const f = hooks.read().sheet_record_of orelse return null;
    return f(object);
}

/// `visit(context, rule)` for each @font-feature-values rule of `document` that holds.
pub fn visitFeatureValues(document: *runtime.Instance, context: *anyopaque, visit: *const fn (context: *anyopaque, rule: *sheet.Rule, layer: u16) void) anyerror!void {
    if (hooks.read().visit_feature_values) |f| return f(document, context, visit);
}

/// `record` is about to change for the first time since its contents were compiled.
pub fn sheetAboutToChange(record: *sheet.SheetRecord) void {
    if (hooks.read().sheet_about_to_change) |f| f(record);
}

/// The CSS rule the CSSRule object `object` is over.
pub fn cssRuleOf(object: *runtime.Instance) ?*sheet.Rule {
    const f = hooks.read().css_rule_of orelse return null;
    return f(object);
}

/// The native CSS representation owned by this CSSStyleValue, if any.
pub fn styleValueOf(object: *runtime.Instance) ?*@import("typed_om.zig").NativeValue {
    const f = hooks.read().style_value_of orelse return null;
    return f(object);
}

/// The live source owned by this StylePropertyMapReadOnly.
pub fn propertyMapOf(object: *runtime.Instance) ?*@import("typed_om.zig").PropertyMap {
    const f = hooks.read().property_map_of orelse return null;
    return f(object);
}

/// The adopted style sheets of `scope`, a Document or a ShadowRoot.
pub fn adoptedSheetsOf(scope: *runtime.Instance) ?*adopted.AdoptedSheets {
    if (hooks.read().document_adopted_sheets) |f| if (f(scope)) |a| return a;
    if (hooks.read().shadow_root_adopted_sheets) |f| if (f(scope)) |a| return a;
    return null;
}

pub fn reportMediaQueryList(list: *runtime.Instance) void {
    const f = hooks.read().report_media_query_list orelse return;
    f(list);
}

pub fn svgImageResourceChanged(element: *runtime.Instance) void {
    const f = hooks.read().svg_image_resource_changed orelse return;
    f(element);
}

pub fn svgUseResourceChanged(element: *runtime.Instance) void {
    const f = hooks.read().svg_use_resource_changed orelse return;
    f(element);
}

pub fn svgParseResourceDocument(document: *runtime.Instance, bytes: []const u8, content_type: []const u8) !bool {
    const f = hooks.read().svg_parse_resource_document orelse return error.InvalidState;
    return try f(document, bytes, content_type);
}

pub fn fontFaceOf(face: *runtime.Instance) ?*@import("font_loading.zig").Face {
    const f = hooks.read().font_face_of orelse return null;
    return f(face);
}

/// View Transitions 2 §10.4 (hook view_transition_classes): false with no
/// active transition, so a class selector matches nothing outside one.
pub fn viewTransitionClasses(originating: *runtime.Instance, name: []const u8, classes: []const []const u8) bool {
    const f = hooks.read().view_transition_classes orelse return false;
    return f(originating, name, classes);
}

/// View Transitions 1 §3.1 (hook view_transition_only_child): false with no
/// active transition - with none there is no view transition tree.
pub fn viewTransitionOnlyChild(originating: *runtime.Instance, pseudo: []const u8) bool {
    const f = hooks.read().view_transition_only_child orelse return false;
    return f(originating, pseudo);
}

pub fn importInserted(record: *sheet.SheetRecord, slot: u32, href: []const u8) void {
    const f = hooks.read().import_inserted orelse return;
    f(record, slot, href);
}

pub fn inViewTransition(root: *runtime.Instance, types: ?[]const []const u8) bool {
    const f = hooks.read().in_view_transition orelse return false;
    return f(root, types);
}

pub fn followViewTransitionTypes(types: *runtime.Instance, transition: *runtime.Instance) void {
    if (hooks.read().follow_view_transition_types) |f| f(types, transition);
}

pub fn viewTransitionOf(instance: *runtime.Instance) ?*@import("../view_transitions.zig").Transition {
    const f = hooks.read().view_transition_of orelse return null;
    return f(instance);
}

pub fn fontSetOf(set: *runtime.Instance) ?*@import("font_loading.zig").Set {
    const f = hooks.read().font_set_of orelse return null;
    return f(set);
}
