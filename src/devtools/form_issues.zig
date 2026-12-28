//! What is wrong with a page's fields and labels, by what a browser fills in for a person and what a screen reader says (GitHub #49): Chrome's
//! form issues (components/autofill/content/renderer/form_autofill_issues.cc has them), by the 68 pages that were asked of Chrome 160
//! (wpt-results/lanes/cmds1/evidence/issues49/forms-chrome160.txt). Chrome tells each two or three times, at the parser's end and at the load;
//! here a look tells it once.

const std = @import("std");
const Allocator = std.mem.Allocator;
const dom = @import("dom");
const html = @import("html");
const interfaces = @import("interfaces");
const runtime = @import("runtime");
const Kind = @import("protocol/root.zig").Audits.GenericIssueErrorType;
const autofill = html.autofill;

const attribute = dom.accessibility.attribute;
const NodeBase = dom.NodeBase;

pub const Found = struct {
    kind: Kind,
    element: *runtime.Instance,
    /// The one that is wrong; "" for one that is not there.
    attribute: []const u8 = "",
};

/// Of the fields beyond it nothing is said, as in Chrome.
const most_fields = 100;

const Field = struct { element: *runtime.Instance, id: []const u8, name: []const u8 };

/// Of `document`, its shadow trees too, in `arena`. Each element is BORROWED: no script runs meanwhile.
pub fn of(arena: Allocator, document: *runtime.Instance) Allocator.Error![]const Found {
    var fields: std.ArrayListUnmanaged(Field) = .empty;
    var labels: std.ArrayListUnmanaged(*runtime.Instance) = .empty;
    var trees: std.ArrayListUnmanaged(*NodeBase) = .empty;
    try trees.append(arena, dom.instance_bridge.getNodeBase(document) orelse return &.{});
    while (trees.pop()) |tree| {
        var next: ?*NodeBase = tree;
        while (next) |node| : (next = dom.refcount.nextInTree(tree, node)) {
            if (node.is_shadow_host) if (dom.tree_helpers.shadowRootForHost(node)) |root| try trees.append(arena, root);
            const element = dom.accessibility.instance(node) orelse continue;
            if (!dom.accessibility.isHtml(element)) continue;
            const name = dom.accessibility.localName(element);
            if (std.mem.eql(u8, name, "label")) {
                try labels.append(arena, element);
            } else if (fields.items.len < most_fields and isField(element, name)) {
                try fields.append(arena, .{ .element = element, .id = attribute(element, "id") orelse "", .name = attribute(element, "name") orelse "" });
            }
        }
    }
    if (fields.items.len == 0) return &.{};
    var found: std.ArrayListUnmanaged(Found) = .empty;
    for (fields.items) |field| try ofField(arena, field, fields.items, &found);
    for (labels.items) |label| try ofLabel(arena, label, fields.items, &found);
    return found.items;
}

/// Whether a browser fills it in: a text of some kind, a day or a month, or a choice.
fn isField(element: *runtime.Instance, name: []const u8) bool {
    if (std.mem.eql(u8, name, "textarea") or std.mem.eql(u8, name, "select")) return true;
    if (!std.mem.eql(u8, name, "input")) return false;
    const its = attribute(element, "type") orelse return true;
    for ([_][]const u8{ "checkbox", "radio", "hidden", "submit", "button", "reset", "image", "file", "range", "color", "time", "week", "datetime-local" }) |other| if (std.ascii.eqlIgnoreCase(its, other)) return false;
    return true;
}

fn ofField(arena: Allocator, field: Field, fields: []const Field, found: *std.ArrayListUnmanaged(Found)) Allocator.Error!void {
    const element = field.element;
    if (field.id.len == 0 and field.name.len == 0) try found.append(arena, .{ .kind = .FormEmptyIdAndNameAttributesForInputError, .element = element });
    if (field.id.len != 0) for (fields) |other| if (other.element != element and std.mem.eql(u8, other.id, field.id)) {
        try found.append(arena, .{ .kind = .FormDuplicateIdForInputError, .element = element, .attribute = "id" });
        break;
    };
    if (attribute(element, "aria-labelledby")) |names| {
        var each = std.mem.tokenizeAny(u8, names, " \t\n\r\x0c");
        while (each.next()) |id| if (dom.element_references.byId(element, id) == null) {
            try found.append(arena, .{ .kind = .FormAriaLabelledByToNonExistingIdError, .element = element, .attribute = "aria-labelledby" });
            break;
        };
    }
    if (attribute(element, "autocomplete")) |value| {
        if (value.len == 0) try found.append(arena, .{ .kind = .FormAutocompleteAttributeEmptyError, .element = element, .attribute = "autocomplete" });
    } else if (autofill.isFieldName(field.id) or autofill.isFieldName(field.name)) {
        try found.append(arena, .{ .kind = .FormInputAssignedAutocompleteValueToIdOrNameAttributeError, .element = element, .attribute = if (autofill.isFieldName(field.id)) "id" else "name" });
    }
}

fn ofLabel(arena: Allocator, label: *runtime.Instance, fields: []const Field, found: *std.ArrayListUnmanaged(Found)) Allocator.Error!void {
    const wanted = attribute(label, "for") orelse {
        if (html.form_associated.labeledControl(label) == null) try found.append(arena, .{ .kind = .FormLabelHasNeitherForNorNestedInputError, .element = label });
        return;
    };
    var named = false;
    for (fields) |field| {
        if (field.id.len != 0 and std.mem.eql(u8, field.id, wanted)) return;
        if (field.name.len != 0 and std.mem.eql(u8, field.name, wanted)) named = true;
    }
    // A control that no browser fills in has its label too.
    if (wanted.len != 0) if (html.form_associated.labeledControl(label) != null) return;
    try found.append(arena, .{ .kind = if (named) .FormLabelForNameError else .FormLabelForMatchesNonExistingIdError, .element = label, .attribute = "for" });
}
