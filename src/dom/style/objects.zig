//! The CSSOM objects over the style models: one CSSStyleSheet per
//! `SheetRecord`, one CSSRule object per `rules.Rule`, made the first time
//! script reaches them and kept, while script can still reach them, by the
//! objects that lead to them - never by the models, which only link back to
//! their object for identity (`style.sheet === document.styleSheets[0]`,
//! `cssRules[0] === cssRules[0]`).
//!
//! Blink keeps these by tracing: a style element its sheet's object
//! (StyleElement, LinkStyle: sheet_), that the object of each of its rules
//! (CSSStyleSheet's child_rule_cssom_wrappers_, a group rule's object
//! likewise), a rule's object its parent's (CSSRule::Trace visits parent_),
//! an @import rule's its sheet's (style_sheet_) and that its rule's
//! (owner_rule_). So whoever reaches one of them reaches them all, until a
//! rule is removed or the sheet's element lets it go.
//!
//! Here that is what is said, once: THE OBJECTS OF A SHEET LIVE TOGETHER
//! (`traceSheet`). While the collector reaches one of them, or the document
//! whose element owns the sheet, it is told of all there are, of the sheets
//! that it imports and of the one that imports it: by the models, which name
//! their objects, and with no edge drawn between two of them. A sheet's object
//! had one private property for each of its rules' objects, and each of those
//! one back: 17,000 instructions for a rule that a script looked at (Chrome:
//! 12,000 with its declarations), and an object with a private property is one
//! that no young collection drops, so all of them stayed as long as the sheet.
//!
//! So an object that script let go of goes with the next young collection, and
//! the next look makes another: nobody can tell, unless script put something
//! on it, and then the engine keeps it for this walk to name
//! (engine.wrapForWalk).
//!
//! The object of a style rule's declarations, `rule.style`, is one of them
//! (`declarationsObject`), and so is a sheet's `cssRules` (`sheetRules`). What
//! hangs from one of them alone - a group rule's `cssRules`, a MediaList,
//! another rule's `style` - is tied to it by edges of its own (the generated
//! [SameObject] attributes'), which keep the one it hangs from too: V8 drops
//! no wrapper that has one written on it.
//!
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssstylesheet-interface
//! Spec: https://drafts.csswg.org/cssom-1/#the-cssrule-interface

const std = @import("std");
const runtime = @import("runtime");
const engine = @import("engine");
const interfaces = @import("interfaces");
const sheet_mod = @import("sheet.zig");
const rules_mod = @import("rules.zig");

const SheetRecord = sheet_mod.SheetRecord;
const Rule = rules_mod.Rule;
const hooks = @import("hooks.zig");

/// The traced slots, in the "CSSOM:" namespace.
pub const slots = struct {
    pub const parent: engine.TracedSlot = .{ .name = "CSSOM:parent" };
    pub const parent_rule: engine.TracedSlot = .{ .name = "CSSOM:parentRule" };
    pub const font_feature_map_owner: engine.TracedSlot = .{ .name = "CSSOM:fontFeatureMapOwner" };

    pub fn fontFeatureMap(block: @import("css").font_feature_values.Block) engine.TracedSlot {
        return .{ .name = switch (block) {
            .swash => "CSSOM:fontFeature:swash",
            .stylistic => "CSSOM:fontFeature:stylistic",
            .ornaments => "CSSOM:fontFeature:ornaments",
            .annotation => "CSSOM:fontFeature:annotation",
            .character_variant => "CSSOM:fontFeature:characterVariant",
            .styleset => "CSSOM:fontFeature:styleset",
        } };
    }
};

/// What an object of a rule's or of a sheet's keeps, in its own state, where it stays until the object goes: a rule's own (`Rule.object`), the one
/// of its declarations (`Rule.style_object`), or the list of a sheet's rules (`SheetRecord.list`). The rule or the sheet names it there, for there
/// to be one, and the sheet that it is of names it among all of its objects (`SheetRecord.views`).
pub const View = struct {
    instance: *runtime.Instance,
    /// Held; null for a sheet's list.
    rule: ?*Rule,
    /// The sheet, held; null once the rule was removed, and for one that never was in any.
    record: ?*SheetRecord = null,
    /// Where it is in `record.views`.
    at: u32 = 0,

    pub const Of = enum { rule, declarations };

    /// Of `instance`, which is being made for `rule`.
    pub fn begin(self: *View, instance: *runtime.Instance, rule: *Rule, comptime of: Of) !void {
        self.* = .{ .instance = instance, .rule = rule };
        if (rule.sheet()) |record| try self.enterSheet(record);
        rule.ref();
        switch (of) {
            .rule => rule.object = self,
            .declarations => rule.style_object = self,
        }
    }

    /// Of `instance`, which is being made for the list of `record`'s rules.
    pub fn beginList(self: *View, instance: *runtime.Instance, record: *SheetRecord) !void {
        self.* = .{ .instance = instance, .rule = null };
        try self.enterSheet(record);
        record.list = self;
    }

    pub fn end(self: *View) void {
        const held = self.rule;
        if (held) |rule| {
            if (rule.object == self) rule.object = null;
            if (rule.style_object == self) rule.style_object = null;
        } else if (self.record) |record| {
            if (record.list == self) record.list = null;
        }
        self.leaveSheet();
        if (held) |rule| rule.unref();
    }

    fn enterSheet(self: *View, record: *SheetRecord) !void {
        // Each of them leads to the sheet's own, which a constructor made as it makes any other.
        if (!record.object_is_named) if (record.object.get()) |object| if (engine.hasWrapper(object)) {
            try engine.wrapForWalk(object);
            record.object_is_named = true;
        };
        self.at = @intCast(record.views.items.len);
        try record.views.append(record.allocator, self);
        record.ref();
        self.record = record;
    }

    fn leaveSheet(self: *View) void {
        const record = self.record orelse return;
        self.record = null;
        const views = &record.views;
        _ = views.swapRemove(self.at);
        if (self.at < views.items.len) views.items[self.at].at = self.at;
        if (views.items.len == 0) views.clearAndFree(record.allocator);
        record.unref();
    }
};

/// The object of `view`, unless the collector took its wrapper: that one waits for its end, and the next look makes another.
pub inline fn offered(view: ?*const View) ?*runtime.Instance {
    const its = view orelse return null;
    return if (runtime.instance_lifecycle.isWrapperCollected(its.instance)) null else its.instance;
}

/// `object`, which was made for script just now, with its wrapper: that owns it, as the model that names it does not.
fn forScript(object: *runtime.Instance) engine.Error!*runtime.Instance {
    engine.wrapForWalk(object) catch |err| {
        runtime.gc.releaseFreshResult(object);
        return err;
    };
    return object;
}

/// The CSSStyleSheet object of `record`, made now (in `realm`) if it has
/// none.
pub fn sheetObject(record: *SheetRecord, realm: runtime.Context) anyerror!*runtime.Instance {
    if (record.object.get()) |object| return object;
    const object = try forScript(try interfaces.CSSStyleSheet.initWith(realm.allocator, realm, .{ .sheet_record = record }));
    record.object.set(object);
    record.object_is_named = true;
    // From here the document's walk asks its sheets for their objects.
    if (documentOfSheet(record)) |document| if (hooks.engineOf(document)) |its| {
        its.names_sheet_objects = true;
    };
    return object;
}

/// The CSSRuleList of `record`'s rules, `cssRules` of its object, made now (in
/// `realm`) if it has none.
pub fn sheetRules(record: *SheetRecord, realm: runtime.Context) anyerror!*runtime.Instance {
    if (offered(record.list)) |list| return list;
    return forScript(try interfaces.CSSRuleList.initWith(realm.allocator, realm, .{ .rules_of = sheet_mod.RulesOf{ .sheet = record } }));
}

/// The document whose style engine has the element that owns `record`'s sheet, or the one that imports it: null for a constructed sheet, and
/// for one whose element let it go.
fn documentOfSheet(record: *SheetRecord) ?*runtime.Instance {
    const top = switch (topOf(record)) {
        .sheet => |sheet| sheet,
        .rule => return null,
    };
    return interfaces.Node.get_ownerDocument(top.owner_node orelse return null) catch null;
}

/// What leads to the objects of a sheet: the sheet that no other imports, or a rule that was removed, which no sheet has.
const Top = union(enum) { sheet: *SheetRecord, rule: *Rule };

fn topOf(record: *SheetRecord) Top {
    return if (record.owner_rule) |rule| topOfRule(rule) else .{ .sheet = record };
}

fn topOfRule(rule: *Rule) Top {
    var top = rule;
    while (true) {
        while (top.parent_rule) |parent| top = parent;
        const record = top.parent_sheet orelse return .{ .rule = top };
        top = record.owner_rule orelse return .{ .sheet = record };
    }
}

/// The collector reached an object of `record`'s sheet, or the document whose element owns it: the wrappers of all of the sheet's objects are
/// kept, of those that it imports and of the one that imports it. Once for them all in a collection. In the collector's atomic pause
/// (runtime.VTable.trace_held_nodes): reads only.
pub fn traceSheet(record: *SheetRecord, tracer: *engine.Tracer) void {
    traceFrom(topOf(record), tracer);
}

/// `traceSheet` from the object of `rule`.
pub fn traceRule(rule: *Rule, tracer: *engine.Tracer) void {
    traceFrom(topOfRule(rule), tracer);
}

fn traceFrom(top: Top, tracer: *engine.Tracer) void {
    switch (top) {
        // Most sheets of a page of many were never asked for an object: no note is taken of those.
        .sheet => |record| if (mayHaveObjects(record) and engine.traceVisitOnce(tracer, record)) traceRecord(record, tracer),
        .rule => |rule| if (engine.traceVisitOnce(tracer, rule)) traceRemoved(rule, tracer),
    }
}

fn mayHaveObjects(record: *const SheetRecord) bool {
    return record.object.instance != null or record.views.items.len != 0 or record.import_slots.items.len != 0;
}

fn traceRecord(record: *SheetRecord, tracer: *engine.Tracer) void {
    if (record.object.get()) |object| engine.traceWrapperOf(tracer, object);
    for (record.views.items) |view| engine.traceWrapperOf(tracer, view.instance);
    for (record.import_slots.items) |slot| if (slot) |rule| if (rule.data.import.child) |child| traceRecord(child, tracer);
}

/// A removed rule, and those in it: few, and on no sheet's list.
fn traceRemoved(rule: *Rule, tracer: *engine.Tracer) void {
    for ([_]?*const View{ rule.object, rule.style_object }) |view| if (view) |its| engine.traceWrapperOf(tracer, its.instance);
    if (rule.data == .import) if (rule.data.import.child) |child| traceRecord(child, tracer);
    if (rule.children()) |list| for (list.items) |child| traceRemoved(child, tracer);
}

/// The CSSRule object of `rule`, made now (in `realm`) if it has none, of
/// the interface its kind is.
pub fn ruleObject(rule: *Rule, realm: runtime.Context) anyerror!*runtime.Instance {
    if (offered(rule.object)) |object| return object;
    const args = .{ .css_rule = rule };
    const a = realm.allocator;
    return forScript(try switch (rule.kind()) {
        .style => interfaces.CSSStyleRule.initWith(a, realm, args),
        .nested_declarations => interfaces.CSSNestedDeclarations.initWith(a, realm, args),
        .container => interfaces.CSSContainerRule.initWith(a, realm, args),
        .scope => interfaces.CSSScopeRule.initWith(a, realm, args),
        .import => interfaces.CSSImportRule.initWith(a, realm, args),
        .media => interfaces.CSSMediaRule.initWith(a, realm, args),
        .supports => interfaces.CSSSupportsRule.initWith(a, realm, args),
        .layer_block => interfaces.CSSLayerBlockRule.initWith(a, realm, args),
        .layer_statement => interfaces.CSSLayerStatementRule.initWith(a, realm, args),
        .starting_style => interfaces.CSSStartingStyleRule.initWith(a, realm, args),
        .namespace => interfaces.CSSNamespaceRule.initWith(a, realm, args),
        .font_face => interfaces.CSSFontFaceRule.initWith(a, realm, args),
        .page => interfaces.CSSPageRule.initWith(a, realm, args),
        .margin => interfaces.CSSMarginRule.initWith(a, realm, args),
        .font_feature_values => interfaces.CSSFontFeatureValuesRule.initWith(a, realm, args),
        .font_palette_values => interfaces.CSSFontPaletteValuesRule.initWith(a, realm, args),
        .counter_style => interfaces.CSSCounterStyleRule.initWith(a, realm, args),
        .position_try => interfaces.CSSPositionTryRule.initWith(a, realm, args),
        .property => interfaces.CSSPropertyRule.initWith(a, realm, args),
        .keyframes => interfaces.CSSKeyframesRule.initWith(a, realm, args),
        .keyframe => interfaces.CSSKeyframeRule.initWith(a, realm, args),
        .view_transition => interfaces.CSSViewTransitionRule.initWith(a, realm, args),
        .function => interfaces.CSSFunctionRule.initWith(a, realm, args),
        .function_declarations => interfaces.CSSFunctionDeclarations.initWith(a, realm, args),
    });
}

/// The object of the declarations of `rule`, a style rule, made now (in
/// `realm`) if it has none.
pub fn declarationsObject(rule: *Rule, realm: runtime.Context) anyerror!*runtime.Instance {
    if (offered(rule.style_object)) |object| return object;
    return forScript(try interfaces.CSSStyleProperties.initWith(realm.allocator, realm, .{ .rule_block_of = rule }));
}

/// `rule` is being removed from its list ("remove a CSS rule" steps 5-6): it
/// has no parents, and its object and those of its own rules live together from
/// here, without the sheet's.
pub fn ruleRemoved(rule: *Rule) void {
    @import("font_loading.zig").disconnectRules(&.{rule});
    const record = rule.sheet();
    rule.parent_rule = null;
    rule.parent_sheet = null;
    if (record) |sheet| if (sheet.views.items.len != 0) leaveSheet(rule);
}

fn leaveSheet(rule: *Rule) void {
    for ([_]?*View{ rule.object, rule.style_object }) |view| if (view) |its| its.leaveSheet();
    if (rule.children()) |list| for (list.items) |child| leaveSheet(child);
}

/// `owner` - a rule object, a declaration, an element's typed style map - keeps
/// `child` in `slot`. An owner script has not wrapped yet is wrapped first: an
/// edge that waits for its owner's wrapper holds the child strongly, and can
/// keep a realm alive (same_object.zig).
pub fn keepFrom(owner: *runtime.Instance, child: *runtime.Instance, slot: engine.TracedSlot) void {
    if (!engine.hasWrapper(owner)) {
        const held = engine.retainValue(owner.ctx, .{ .instance = owner }) catch return;
        held.release();
    }
    // traced-edges: leak-shape: CSSOM and Typed OM objects are named by their models and by each other only through generation links (ObjectLink, InstanceLink), so a lost edge loses identity, never reads a freed object
    engine.traceChild(owner, child, slot);
}

/// A new CSSRuleList of the rules in `rule`, for its object `owner`, whose
/// cssRules it is and which it keeps.
pub fn ruleList(rule: *Rule, owner: *runtime.Instance) !*runtime.Instance {
    const list = try interfaces.CSSRuleList.initWith(owner.ctx.allocator, owner.ctx, .{ .rules_of = sheet_mod.RulesOf{ .rule = rule } });
    // traced-edges: leak-shape: a rule list reads its rules through its model (RulesOf), never through its owner object, so a lost edge loses the owner's identity, never reads a freed object
    engine.traceChild(list, owner, slots.parent);
    return list;
}

/// HTML "associated Document" of `realm`'s global object, when it is a
/// Window.
pub fn associatedDocument(realm: runtime.Context) ?*runtime.Instance {
    const record = realm.realm orelse return null;
    const global: *runtime.Instance = @ptrCast(@alignCast(record.global_object orelse return null));
    if (global.vtable != &interfaces.Window.vtable) return null;
    return interfaces.Window.get_document(global) catch null;
}

/// The document a rule's media are evaluated against: its sheet's owner
/// node's document, else its sheet's constructor document (through the
/// sheets an @import chain leads to).
pub fn documentOfRule(rule: *Rule) ?*runtime.Instance {
    var record = rule.sheet() orelse return null;
    var depth: usize = 0;
    while (depth < 32) : (depth += 1) {
        if (record.owner_node) |owner| return interfaces.Node.get_ownerDocument(owner) catch null;
        if (record.constructorDocument()) |document| return document;
        record = record.parentSheet() orelse return null;
    }
    return null;
}

/// Fonts 4 §12.2 / Q42: each of the rule's six native maps has one live
/// wrapper. The model's link is weak; rule and map trace each other.
pub fn fontFeatureMapObject(rule: *Rule, owner: *runtime.Instance, block: @import("css").font_feature_values.Block) !*runtime.Instance {
    if (rule.data != .font_feature_values) return error.InvalidStateError;
    const link = &rule.data.font_feature_values.objects[@backingInt(block)];
    if (link.get()) |object| return object;
    const object = try interfaces.CSSFontFeatureValuesMap.initWith(owner.ctx.allocator, owner.ctx, .{
        .font_feature_values_of = rule,
        .font_feature_block = block,
    });
    link.set(object);
    keepFrom(owner, object, slots.fontFeatureMap(block));
    return object;
}
