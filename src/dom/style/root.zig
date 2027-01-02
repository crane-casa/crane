//! The style engine (tmp/plans/style-design.md section 3.2): the sheets a
//! document applies, matched against its elements and cascaded into each
//! element's computed style, resolved lazily when something reads it. The
//! pure layer - values, properties, declaration blocks, media queries, the
//! cascade - is src/css.

/// The pure layer this engine drives.
pub const css = @import("css");
pub const hooks = @import("hooks.zig");
pub const sheet = @import("sheet.zig");
pub const sheet_says = @import("sheet_says.zig");
pub const rules = @import("rules.zig");
pub const objects = @import("objects.zig");
pub const cssom = @import("cssom.zig");
pub const adopted = @import("adopted.zig");
pub const element_style = @import("element_style.zig");
pub const environment_variables = @import("environment_variables.zig");
pub const read_environment = @import("read_environment.zig");
pub const ua_sheet = @import("ua_sheet.zig");
pub const engine = @import("engine.zig");
pub const generating_names = @import("generating_names.zig");
pub const hiding_names = @import("hiding_names.zig");
pub const ancestor_filter = @import("ancestor_filter.zig");
pub const inline_style = @import("inline_style.zig");
pub const typed_om = @import("typed_om.zig");
pub const content_visibility = @import("content_visibility.zig");
pub const rendered_legend = @import("rendered_legend.zig");
pub const font_hints = @import("font_hints.zig");
pub const font_loading = @import("font_loading.zig");
pub const layout_fonts = @import("layout_fonts.zig");
pub const matched_properties_cache = @import("matched_properties_cache.zig");
pub const media_texts = @import("media_texts.zig");
pub const match_sharing = @import("match_sharing.zig");
pub const restyle_memo = @import("restyle_memo.zig");
pub const painted = @import("painted.zig");
pub const highlights = @import("highlights.zig");
pub const css_attributes = @import("css_attributes.zig");
pub const member_values = @import("member_values.zig");
pub const used_values = @import("used_values.zig");
pub const inspect = @import("inspect.zig");
pub const invalidation = @import("invalidation.zig");
pub const designations = @import("designations.zig");
pub const text_facts = @import("text_facts.zig");
pub const custom_names = @import("custom_names.zig");
pub const container_sizes = @import("container_sizes.zig");
pub const remembered_sizes = @import("remembered_sizes.zig");
pub const scroll_snaps = @import("scroll_snaps.zig");
pub const generated_text = @import("generated_text.zig");
pub const generated_pictures = @import("generated_pictures.zig");

pub const StyleEngine = engine.StyleEngine;
pub const SheetRecord = sheet.SheetRecord;
pub const Rule = rules.Rule;
pub const MediaOf = sheet.MediaOf;
pub const RulesOf = sheet.RulesOf;
pub const ElementStyle = element_style.ElementStyle;
pub const computedStyle = engine.computedStyle;
pub const scriptStyle = engine.scriptStyle;
/// The custom-property names a computed style lists, kept by its document.
pub const customNames = engine.customNames;
/// What computedStyle answers: a computed style held until released.
pub const HeldStyle = engine.HeldStyle;
/// What rendered text asks of an element's style.
pub const TextFacts = text_facts.TextFacts;
pub const hasComputedStyle = engine.hasComputedStyle;
pub const isBeingRendered = engine.isBeingRendered;
pub const documentHasBoxes = engine.documentHasBoxes;
pub const documentIsShown = engine.documentIsShown;
pub const reportMediaQueryChanges = engine.reportMediaQueryChanges;
pub const page_rules = @import("page_rules.zig");
/// What a page needs for paper alone (html.page_print).
pub const lookAgain = @import("resource_loading.zig").lookAgain;
pub const askForPaper = @import("resource_loading.zig").askForPaper;
pub const setPaper = engine.setPaper;
pub const paperOf = engine.paperOf;
pub const placeOf = engine.placeOf;
pub const setPicture = engine.setPicture;
pub const isPrinted = engine.isPrinted;
pub const scopeSheets = engine.scopeSheets;
pub const slotAssignmentChanged = engine.slotAssignmentChanged;
pub const SlotChange = engine.SlotChange;
pub const dynamicStateChanged = engine.dynamicStateChanged;
pub const hintsChanged = engine.hintsChanged;
pub const inlineValue = inline_style.inlineValue;

/// What a computed CSSStyleDeclaration is of (getComputedStyle's construction
/// argument, CSSOM 7.2 steps 2-3): its element and pseudo-element.
pub const ComputedFor = struct {
    element: *@import("runtime").Instance,
    /// The pseudo-element's name, lowercase, without colons; null for the
    /// element itself. Borrowed for construction (copied).
    pseudo: ?[]const u8 = null,
    /// Step 3.2: the pseudo-element did not parse (or is ::slotted or
    /// ::part) - obj is null, and the declarations are empty.
    no_object: bool = false,
};

/// `record`, a sheet of an element of `document`, was turned on or off, is for
/// other media, or was given an import's sheet.
pub fn sheetFlagsChanged(document: *@import("runtime").Instance, record: *sheet.SheetRecord) void {
    if (hooks.engineOf(document)) |e| e.flagsChanged(document, record);
}

/// A style sheet a load fetched (src/html/style_sheet_loading.zig),
/// `arrived`, for `owner` - a link element's own sheet when `path` is empty,
/// else the sheet of the @import rule `path` names (each index an @import
/// rule's among its sheet's, outermost first). The loader has already
/// decoded the response using CSS Syntax 3 section 3.2, before scanning
/// its @imports; these Unicode characters must not be decoded again.
pub fn deliverSheet(owner: *@import("runtime").Instance, path: []const u32, arrived: *const hooks.Arrived) void {
    // CSS Cascade 5 section 2.2: even an import inserted after loading
    // inherits the parent's resulting encoding, not the document's.
    if (path.len == 0) return hooks.linkSheetArrived(owner, arrived);
    deliverImport(owner, hooks.sheetOf(owner) orelse return, path, arrived);
}

/// An @import's sheet arrived for the import reached from `root` by `path`
/// (`path.len` >= 1; the last index is the rule's import slot in its sheet):
/// it becomes the rule's sheet. `owner` is the node the sheet tree loads
/// for (its realm parses the sheet's url()s). A sheet an inserted @import's
/// load holds (`root`, held by the loader) may no longer be `owner`'s.
pub fn deliverImport(owner: *@import("runtime").Instance, root: *SheetRecord, path: []const u32, arrived: *const hooks.Arrived) void {
    const allocator = owner.ctx.allocator;
    const parent = root.importAt(path[0 .. path.len - 1]) orelse return;
    var options = arrived.options();
    options.mode = root.mode;
    const child = SheetRecord.create(allocator, arrived.text, options) catch return;
    var url_context = parent.urlContext(owner);
    parent.attachImport(parent.parseOptions(&url_context), path[path.len - 1], child) catch return;
    const document = (@import("interfaces").Node.get_ownerDocument(owner) catch null) orelse return;
    sheetFlagsChanged(document, parent);
}

// No refAllDecls here: the dom module's own tests are not V8-linked, and
// the resolver's functions reach the engine. Each file's tests run as it
// is imported; tests/v8/style_engine_test.zig drives the resolver.

// Q73/Q95 and CP-UA-TEST-DISCOVERY: discover the engine and ua_sheet
// pure inline tests without forcing resolver functions that reach the engine.
// Deliberately not refAllDecls.
test {
    _ = engine;
    _ = ua_sheet;
    _ = matched_properties_cache;
    _ = painted;
    _ = page_rules;
    _ = css_attributes;
    _ = member_values;
    _ = @import("font_languages.zig");
}
