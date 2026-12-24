//! The "attribute change steps" (DOM 4.9), which DOM, HTML and SVG define for
//! elements - an iframe's src and srcdoc navigate it, a changed id moves the
//! element in its tree's maps - and which of them a change runs (lane ins653
//! D16, [ruling ins653-27]; GitHub #653).
//!
//! Every attribute an element is given, by the parser, a clone or script,
//! runs them, and most run none: a class or a data-* name on a div. So a
//! change compares no string to find that out. It asks two things:
//!
//! - the attribute's NAME ID (dom.attribute_names). A name in the static
//!   table has its steps written beside it: Element's own (`OwnSteps`, a
//!   comptime table) and the steps an owner installs for one attribute of every
//!   element of a namespace (`installForAttribute`: nonce, href, popover). A
//!   name in no static table has none. WebKit's Element::attributeChanged
//!   switches on NodeName, an integer; Blink and Gecko compare the pointers
//!   of their static names;
//! - the element's TYPE, through its vtable (`node_steps.Steps.
//!   attribute_changed`): the steps of an iframe, an img or an input are
//!   declared by that type's impl, beside its insertion and removing steps,
//!   with the attributes they are for (`TypeSteps`): a class on an input
//!   calls nothing. Blink's and WebKit's virtual parseAttribute /
//!   attributeChanged and Gecko's virtual AfterSetAttr are the same call,
//!   made for every attribute, which then compare its name.
//!
//! An attribute in a namespace runs only the steps that say they take one:
//! an entry installed with `namespaced` (SVG's xlink:href) and an SVG type's
//! own. Every other step is "if namespace is null" in its standard.
//!
//! In a Debug build each change is also planned by the search this replaced,
//! over the names as strings (`Audit`): the steps that ran must be the steps
//! it found, in its order.
//!
//! Spec: https://dom.spec.whatwg.org/#concept-element-attributes-change-ext
//!
//! lint-impls: hook for HTMLIFrameElement, HTMLScriptElement, HTMLDetailsElement, HTMLLinkElement, HTMLInputElement, HTMLSlotElement, HTMLElement, SVGElement, SVGStyleElement, SVGScriptElement

const std = @import("std");
const builtin = @import("builtin");
const hook = @import("hook.zig");
const invariant = @import("invariant");
const runtime = @import("runtime");
const attribute_names = @import("attribute_names.zig");
const element_data = @import("element_data.zig");
const element_name = @import("element_name.zig");
const NameId = attribute_names.NameId;
const NameSet = attribute_names.NameSet;
const Namespace = element_name.Namespace;
const DocumentBits = @import("node_base.zig").NodeBase.DocumentBits;

/// Attribute change steps an owner installs for one attribute
/// (`AttributeSteps`): given the element, the attribute's local name, its
/// old value and new value (null when absent), and its namespace.
pub const Steps = *const fn (
    element: *runtime.Instance,
    local_name: []const u8,
    old_value: ?[]const u8,
    value: ?[]const u8,
    namespace: ?[]const u8,
) void;

/// The attribute change steps of one element type, and the attributes they
/// are for. The type's impl declares them (`node_steps.Steps.
/// attribute_changed`) as `.of(Name, steps)`: the attributes are the tags of
/// the enum `Name`, and the steps are given the tag, not a text. So what the
/// type hears of is what its steps are written for - a `switch` over the names
/// that misses one does not compile, and an attribute they do not name cannot
/// reach them - and a change of any other attribute, a class or a data-* name,
/// calls nothing for the type and is a direct writer's to make (Element
/// `tellsNobody`; lane ins653).
///
/// Gecko's IsAttributeMapped tables name a type's presentational attributes in
/// the same way; its AfterSetAttr, and Blink's and WebKit's virtual functions,
/// are called for every attribute of the type and compare the name.
pub const TypeSteps = struct {
    /// Null: every attribute, by its text (`ofEvery`).
    names: ?NameSet,
    run: *const fn (
        element: *runtime.Instance,
        key: Key,
        local_name: []const u8,
        old_value: ?[]const u8,
        value: ?[]const u8,
        namespace: ?[]const u8,
    ) void,

    /// Whether the steps that a change of the attribute `key` names, one of theirs in no namespace, has on `element` run no script, change no
    /// attribute and tell nobody, as things stand before it. A direct writer (Element `tellsNobody`) makes such a change and runs them
    /// itself; null: it makes none of theirs.
    quiet: ?*const fn (element: *runtime.Instance, key: Key) bool = null,

    /// `of`, with `quiet` for each of the names.
    pub fn ofQuiet(comptime Name: type, comptime steps: fn (*runtime.Instance, Name, ?[]const u8, ?[]const u8) void, comptime quiet: fn (*runtime.Instance, Name) bool) TypeSteps {
        var made: TypeSteps = .of(Name, steps);
        made.quiet = &struct {
            fn ask(element: *runtime.Instance, key: Key) bool {
                inline for (comptime std.enums.values(Name)) |name| {
                    if (key.index == comptime @as(u16, @intCast(@backingInt(attribute_names.comptimeLocalId(@tagName(name)))))) return quiet(element, name);
                }
                return false;
            }
        }.ask;
        return made;
    }

    /// For attributes in no namespace, as all of an HTML element's are.
    pub fn of(comptime Name: type, comptime steps: fn (*runtime.Instance, Name, ?[]const u8, ?[]const u8) void) TypeSteps {
        return inAnyNamespace(Name, struct {
            fn inNone(element: *runtime.Instance, name: Name, old_value: ?[]const u8, value: ?[]const u8, _: ?[]const u8) void {
                steps(element, name, old_value, value);
            }
        }.inNone);
    }

    /// For attributes of these local names in a namespace too, which the steps
    /// are given and judge: an SVG element's xlink:href.
    pub fn inAnyNamespace(comptime Name: type, comptime steps: fn (*runtime.Instance, Name, ?[]const u8, ?[]const u8, ?[]const u8) void) TypeSteps {
        const names = comptime std.enums.values(Name);
        return .{
            .names = comptime named: {
                var list: []const []const u8 = &.{};
                for (names) |name| list = list ++ .{@tagName(name)};
                break :named NameSet.of(list);
            },
            .run = &struct {
                fn run(element: *runtime.Instance, key: Key, _: []const u8, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
                    inline for (names) |name| {
                        if (key.index == comptime @as(u16, @intCast(@backingInt(attribute_names.comptimeLocalId(@tagName(name)))))) return steps(element, name, old_value, value, namespace);
                    }
                }
            }.run,
        };
    }

    /// For every attribute, by its text: a type whose attributes are not all
    /// static names.
    pub fn ofEvery(comptime steps: Steps) TypeSteps {
        return .{ .names = null, .run = &struct {
            fn run(element: *runtime.Instance, _: Key, local_name: []const u8, old_value: ?[]const u8, value: ?[]const u8, namespace: ?[]const u8) void {
                steps(element, local_name, old_value, value, namespace);
            }
        }.run };
    }

    /// Whether a change of the attribute `key` names is one of these steps'.
    pub inline fn takes(self: *const TypeSteps, key: Key) bool {
        const names = if (self.names) |*names| names else return true;
        return key.index != Key.unknown and names.has(NameId.ofStatic(key.index));
    }
};

// ============================================================================
// Element's own steps, by the attribute's name
// ============================================================================

/// Which of the steps Element runs for every element a change of one name
/// has: those written in Element.zig and in the modules it calls, for an
/// attribute in no namespace.
pub const OwnSteps = packed struct(u16) {
    /// HTML "reflecting content attributes": the explicitly set
    /// attr-element or attr-elements goes (dom.element_references).
    references: bool = false,
    /// DOM 4.9: the element's ID (dom.tree_ordered_map).
    id: bool = false,
    /// The names of embed, form, iframe, img and object elements
    /// (dom.tree_ordered_map).
    name: bool = false,
    /// DOM 4.2.2.2: the slottable's name (dom.shadow_dom_algorithms).
    slot: bool = false,
    /// HTML 8.1.8.1: an event handler content attribute.
    event_handler: bool = false,
    /// HTML 3.2.6.5: the style attribute.
    style: bool = false,
    /// HTML 15.3: the background presentational hint is read again.
    background: bool = false,
    /// The value may name a style resource
    /// (style/resource_loading.canCarryResource).
    resource: bool = false,
    /// HTML 4.10.18.3: the control's form owner is reset - its parser
    /// association goes (html.form_associated). A plain input's too, on a
    /// page with no custom element.
    form_association: bool = false,
    /// HTML 4.10.3: the form's past names map (html.form_past_names).
    /// Plain controls' too.
    form_past_names: bool = false,
    /// HTML 4.10.18.3 and 4.10.19.5: the owner and the disabled state of
    /// the form-associated custom elements the change reaches. The only one
    /// of the three that waits for such an element's definition.
    form_owner: bool = false,
    /// None of Element's, but installed for the name: a step that runs no script, which a direct writer runs too
    /// (`AttributeSteps.quiet`).
    installed_quiet: bool = false,
    _unused: u4 = 0,

    /// Whether one of Element's is among them.
    pub inline fn any(self: OwnSteps) bool {
        return @as(u16, @bitCast(self)) & ~@as(u16, @bitCast(OwnSteps{ .installed_quiet = true })) != 0;
    }

    /// The three form steps, which run after the element type's own.
    pub inline fn anyForm(self: OwnSteps) bool {
        return self.form_association or self.form_past_names or self.form_owner;
    }
};

/// Each of `OwnSteps`'s steps and the names that have it. `event_handler` is
/// every static name that starts with "on" (`own_by_name`).
const own_names = .{
    .references = @import("element_references.zig").array_attributes ++ .{ "aria-activedescendant", "popovertarget" },
    .id = .{"id"},
    .name = .{"name"},
    .slot = .{"slot"},
    .style = .{"style"},
    .background = .{"background"},
    .resource = @import("style/resource_loading.zig").resource_attributes,
    .form_association = .{"form"},
    .form_past_names = .{ "form", "id" },
    .form_owner = .{ "form", "id", "disabled" },
    .installed_quiet = .{"href"},
};

/// The steps of each static name in no namespace, by its id. A name listed
/// above that is not in the static table fails the build.
const own_by_name: [attribute_names.names.len]OwnSteps = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [attribute_names.names.len]OwnSteps = @splat(.{});
    for (@typeInfo(@TypeOf(own_names)).@"struct".field_names) |step| {
        for (@field(own_names, step)) |name| @field(table[@backingInt(attribute_names.comptimeLocalId(name))], step) = true;
    }
    for (attribute_names.names, 0..) |name, i| {
        if (name.len > 2 and std.mem.startsWith(u8, name, "on")) table[i].event_handler = true;
    }
    break :blk table;
};

// ============================================================================
// Whether anything is told of a change of a name
// ============================================================================

/// "In every document": a bit no document's facts have.
const any_document: u64 = 1 << 63;
comptime {
    if (@bitOffsetOf(DocumentBits, "_unused") > 63) @compileError("attribute_change_steps: bit 63 of NodeBase.DocumentBits is a fact now");
}

inline fn factsOf(bits: DocumentBits) u64 {
    return @bitCast(bits);
}

/// In which documents Element's own steps for each static name have anything to do beside the element's place in its
/// tree scope's ID map and among the nodes its parent's slots have, which are the tree's own books (`mayTell`): the ID's and
/// `disabled`'s form steps where a form owner is kept, every other step everywhere - headingoffset's fact of its document
/// too, which is no step here (dom.heading_offsets) - but `name`'s, which is five kinds of element's alone.
const own_tells_in: [attribute_names.names.len]u64 = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [attribute_names.names.len]u64 = @splat(0);
    for (&table, own_by_name, 0..) |*tells, own, index| {
        var others = own;
        others.id = false;
        others.name = false;
        others.slot = false;
        others.form_past_names = false;
        others.form_owner = false;
        if (others.any() or @import("heading_offsets.zig").names(NameId.ofStatic(index))) {
            tells.* = any_document;
        } else if (own.form_past_names or own.form_owner) {
            tells.* = factsOf(.{ .form_owners_seen = true });
        }
    }
    break :blk table;
};

const name_attribute = attribute_names.comptimeLocalId("name");

/// Whether a change of the attribute `name`, in no namespace, of `element` can have a step of the name's - Element's
/// own, or one installed for it (`installForAttribute`) - with anything to do beside the ID map, the parent's slots and the
/// quiet steps, in a document with the facts `seen`. One of the questions of a direct writer (Element's `tellsNobody`): a name whose steps are
/// not known to be idle answers yes.
pub inline fn mayTell(name: NameId, element: *const element_name.ElementName, seen: DocumentBits) bool {
    // A name of a Browser's own table has no step in no namespace (`Key.ofDynamic`).
    if (!name.isStatic()) return false;
    const index: u32 = @backingInt(name);
    if (index >= attribute_names.names.len) return true;
    // The name of an embed, a form, an iframe, an img or an object, by which their tree scope finds them (dom.tree_ordered_map).
    if (name == name_attribute and element.named_type != .other) return true;
    const tables = entries.read();
    const facts = factsOf(seen) | any_document;
    if (tables.tells_in[index] & facts == 0) return false;
    // Somewhere it does. href's do in SVG, where one loads a script.
    return element.namespace != .html or tables.tells_in_html[index] & facts != 0;
}

// ============================================================================
// A change's key
// ============================================================================

/// What the name of a changed attribute says about its steps.
pub const Key = struct {
    /// The static id of its LOCAL name - which `namespaced` qualifies - or
    /// `unknown` for a name no static table has: no step takes it.
    index: u16,
    /// Whether the attribute has a namespace.
    namespaced: bool,

    const unknown = std.math.maxInt(u16);

    /// The key of the attribute named `id`, whose record is `name`. An
    /// attribute in no namespace with a static name always carries the
    /// static id: `attribute_names.intern`, the one maker of ids, asks the
    /// static table first.
    pub inline fn of(id: NameId, name: *const attribute_names.QualifiedName) Key {
        if (id.isStatic()) {
            const index: u32 = @backingInt(id);
            if (index < attribute_names.names.len) return .{ .index = @intCast(index), .namespaced = false };
            return .{ .index = foreign_local[index - attribute_names.names.len], .namespaced = true };
        }
        return ofDynamic(name);
    }

    /// `of` for an attribute known to be in no namespace: nothing read of its record.
    pub inline fn inNoNamespace(id: NameId) Key {
        return .{ .index = if (id.isStatic()) @intCast(@backingInt(id)) else unknown, .namespaced = false };
    }

    /// A name of this Browser's own table: in no namespace it is in no
    /// static table, and it has no step. One in a namespace is looked up by
    /// its local name, for the steps that take a namespace.
    noinline fn ofDynamic(name: *const attribute_names.QualifiedName) Key {
        const local: ?NameId = if (name.namespace_uri == null and name.prefix == null) null else attribute_names.staticLocalId(name.local_name);
        return .{
            .index = if (local) |id| @intCast(@backingInt(id)) else unknown,
            .namespaced = name.namespace_uri != null,
        };
    }

    /// Element's own steps for the change.
    pub inline fn own(self: Key) OwnSteps {
        if (self.namespaced or self.index == unknown) return .{};
        return own_by_name[self.index];
    }
};

/// The static local name of each of `attribute_names.foreign`.
const foreign_local: [attribute_names.foreign.len]u16 = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [attribute_names.foreign.len]u16 = undefined;
    for (attribute_names.foreign, 0..) |name, i| {
        table[i] = if (attribute_names.staticLocalId(name.local_name)) |id| @intCast(@backingInt(id)) else Key.unknown;
    }
    break :blk table;
};

// ============================================================================
// The steps an owner installs for one attribute
// ============================================================================

/// A namespace-wide attribute step, and an optional reader for its private
/// value. The reader borrows until that value next changes; IDL getters copy.
pub const AttributeSteps = struct {
    change: Steps,
    read: ?*const fn (element: *runtime.Instance) []const u8 = null,
    /// Whether the step takes the attribute in a namespace too, and says
    /// itself which: SVG's href, in none or in the XLink namespace. Any
    /// other step is not called for one.
    namespaced: bool = false,
    /// Whether the change has anything to do for a copy that "clone a node" has just made
    /// (`actsOnCopy`), given the copied attribute's value; null when it may have for any.
    acts_on_copy: ?*const fn (copies: *Copies, value: []const u8) bool = null,
    /// The step is for an element in a document's tree alone, so it has nothing to do for a copy, whatever its value: a copy
    /// is in none, and when it comes to one the insertion steps are its.
    in_document_alone: bool = false,
    /// The facts (NodeBase.DocumentBits) one of which the element's node document must have for the
    /// step to have anything to do: a change in any other document skips it. None: it may in every one.
    only_where: DocumentBits = .{},
    /// The step runs no script, queues nothing and lets go of nothing that script may hold: what it changes is the element's
    /// own. A direct writer runs it too (`runQuiet`), so its name is one of `own_names.installed_quiet`.
    quiet: bool = false,

    inline fn onlyWhere(self: *const AttributeSteps) u64 {
        const facts = factsOf(self.only_where);
        return if (facts == 0) any_document else facts;
    }
};

/// The copies of one "clone a node", for a step that asks their node document something before it
/// knows whether a copied attribute has a change to make (`AttributeSteps.acts_on_copy`): each
/// answer is asked once a clone. Nothing in a clone changes one - no script runs in it, and a copy
/// is in no document's tree.
pub const Copies = struct {
    document: *runtime.Instance,
    /// Whether the document's base URL is a blob URL (hyperlink_url_origin.actsOnCopy).
    base_is_blob: ?bool = null,
};

const AttributeEntry = struct {
    /// The elements it is for: those in `element_namespace`, whose URI is
    /// compared only for a namespace `element_name.Namespace` does not name.
    element_namespace: []const u8,
    namespace: Namespace,
    attribute: []const u8,
    steps: AttributeSteps,

    inline fn takes(self: *const AttributeEntry, namespace: Namespace, uri: ?[]const u8) bool {
        if (self.namespace != namespace) return false;
        return namespace != .other or std.mem.eql(u8, self.element_namespace, uri orelse return false);
    }
};

/// Per (namespace, attribute) steps: nine at lane quick1 (2026-11-12: the
/// nonce step for each of the three namespaces whose elements include
/// HTMLOrSVGOrMathMLElement), ten with the SVG style element's media step
/// (quick1 b4), eleven with the SVG script element's href step (lane blk2);
/// past the bound, the process start panics. Two owners may install steps
/// for one (namespace, attribute) - SVG's href is a resource reference
/// (style/svg_resources.zig) and an SVG script's URL - and each runs.
const max_attribute_entries = 16;
/// A bit per entry of `Tables.attributes`.
const EntryMask = u16;
comptime {
    if (@bitSizeOf(EntryMask) < max_attribute_entries) @compileError("attribute_change_steps: an EntryMask has a bit per entry");
}

const Tables = struct {
    attributes: hook.List(AttributeEntry, max_attribute_entries) = .empty,
    /// For each static name, its entries in `attributes`: read by the
    /// attribute's id. Rebuilt by each install, in the same write.
    by_name: [attribute_names.names.len]EntryMask = @splat(0),
    /// The entries that take an attribute in a namespace.
    namespaced: EntryMask = 0,
    /// For each static name, whether a change of it can act on a copy (`actsOnCopy`). Rebuilt with
    /// `by_name`.
    on_copy: [attribute_names.names.len]OnCopy = own_on_copy,
    /// For each static name, in which documents one of its steps, but the quiet ones, has anything to do (`mayTell`): for an
    /// element of any namespace, and for an HTML element. Rebuilt with `by_name`.
    tells_in: [attribute_names.names.len]u64 = own_tells_in,
    tells_in_html: [attribute_names.names.len]u64 = own_tells_in,
    /// Debug: every element type's steps by its local name, for the search
    /// `Audit` makes.
    searched: if (audits) Searched else void = if (audits) .{} else {},

    fn index(self: *Tables) void {
        self.by_name = @splat(0);
        self.namespaced = 0;
        self.tells_in = own_tells_in;
        self.tells_in_html = own_tells_in;
        for (self.attributes.slice(), 0..) |entry, i| {
            const bit = @as(EntryMask, 1) << @intCast(i);
            const id = attribute_names.staticLocalId(entry.attribute) orelse
                std.debug.panic("attribute_change_steps: steps installed for \"{s}\", which attribute_names.names does not have: a change finds its steps by the static id", .{entry.attribute});
            self.by_name[@backingInt(id)] |= bit;
            if (entry.steps.quiet) {
                if (!own_by_name[@backingInt(id)].installed_quiet) std.debug.panic("attribute_change_steps: a quiet step installed for \"{s}\", which own_names.installed_quiet does not have: a direct writer would leave it out", .{entry.attribute});
            } else {
                self.tells_in[@backingInt(id)] |= entry.steps.onlyWhere();
                if (entry.namespace == .html) self.tells_in_html[@backingInt(id)] |= entry.steps.onlyWhere();
            }
            if (entry.steps.namespaced) self.namespaced |= bit;
        }
        for (&self.on_copy, own_on_copy, self.by_name) |*acts, own, installed| acts.* = if (own == .no and self.anyForCopies(installed)) .asks else own;
    }

    /// Whether one of the entries `installed` is for more than an element in a document's tree.
    fn anyForCopies(self: *const Tables, installed: EntryMask) bool {
        var bits = installed;
        while (bits != 0) : (bits &= bits - 1) if (!self.attributes.slice()[@ctz(bits)].steps.in_document_alone) return true;
        return false;
    }

    inline fn entriesOf(self: *const Tables, key: Key) EntryMask {
        if (key.index == Key.unknown) return 0;
        const entries_of_name = self.by_name[key.index];
        return if (key.namespaced) entries_of_name & self.namespaced else entries_of_name;
    }
};
/// Process-wide, written once at start-up (hook.zig).
var entries: hook.Hook(Tables) = .init(.{});

/// Whether a change of a name can act on a copy (`actsOnCopy`).
pub const OnCopy = enum(u8) {
    no,
    yes,
    /// It has installed steps: one for the element's namespace says (`AttributeSteps.acts_on_copy`).
    asks,
};

/// The names whose own steps (`OwnSteps`) can act on a copy: an event handler attribute and the
/// inline style are kept beside the attribute, and a background may be a style resource of an
/// element in no tree.
const own_on_copy: [attribute_names.names.len]OnCopy = blk: {
    @setEvalBranchQuota(1_000_000);
    var table: [attribute_names.names.len]OnCopy = @splat(.no);
    for (&table, own_by_name) |*acts, own| {
        if (own.event_handler or own.style or own.background) acts.* = .yes;
    }
    break :blk table;
};

/// `actsOnCopy` of the name alone, one in no namespace: whether a change of it can do anything for an element just made, for
/// no value and in no document (`.no`), always (`.yes`), or as `actsOnCopy` says of each (`.asks`).
pub fn nameOnCopy(name: attribute_names.NameId) OnCopy {
    // A name of a Browser's own table has a step only in a namespace (`Key.ofDynamic`).
    if (!name.isStatic()) return .no;
    const index: u32 = @backingInt(name);
    return if (index < attribute_names.names.len) entries.read().on_copy[index] else .yes;
}

/// Whether "handle attribute changes" for `entry`, an attribute of an element named `element`,
/// with a null old value, can do anything for a copy "clone a node" has just made from its source
/// (dom.node_copy) - an element with no parent and no rare data, that nothing observes, whose type
/// declares no steps of its own. The other steps ask for what such an element has not: a tree
/// scope's maps (id, name), a slot (slot), element references kept beside it (references), a
/// connected tree (resource), a kept form owner or a form's past names (the three form steps). The
/// type's own steps are the caller's to ask (`TypeSteps.takes`). A Debug build holds each skip to
/// that (`auditCopySkip`).
pub inline fn actsOnCopy(copies: *Copies, element: *const element_name.ElementName, tables: element_data.Tables, entry: element_data.Entry) bool {
    const acts = acts: {
        if (!entry.name.isStatic()) {
            // A name of this Browser's own table has a step only in a namespace (`Key.ofDynamic`).
            const name = tables.name(entry.name);
            break :acts name.namespace_uri != null or name.prefix != null;
        }
        const index: u32 = @backingInt(entry.name);
        // An attribute in a namespace, by its own steps' word.
        if (index >= attribute_names.names.len) break :acts true;
        break :acts switch (entries.read().on_copy[index]) {
            .no => false,
            .yes => true,
            .asks => installedActOnCopy(copies, element, index, tables.value(entry.value)),
        };
    };
    if (audits and !acts) auditCopySkip(copies, element, tables.name(entry.name), tables.value(entry.value));
    return acts;
}

/// Whether some step installed for the static name `index`, in no namespace, on `element`'s
/// namespace has something to do for a copy whose attribute has `value`.
fn installedActOnCopy(copies: *Copies, element: *const element_name.ElementName, index: u32, value: []const u8) bool {
    const tables = entries.read();
    var bits = tables.by_name[index];
    while (bits != 0) : (bits &= bits - 1) {
        const entry = &tables.attributes.slice()[@ctz(bits)];
        if (entry.steps.in_document_alone or !entry.takes(element.namespace, element.namespace_uri)) continue;
        const acts = entry.steps.acts_on_copy orelse return true;
        if (acts(copies, value)) return true;
    }
    return false;
}

/// Debug: every step the search by strings finds for the attribute `name` of `element`, whose
/// change a copy skipped (`actsOnCopy`), is one that has nothing to do there.
fn auditCopySkip(copies: *Copies, element: *const element_name.ElementName, name: *const attribute_names.QualifiedName, value: []const u8) void {
    const audit = Audit.begin(element, name.namespace_uri, name.local_name);
    for (audit.expected.slice()) |step| {
        const idle = switch (step.kind) {
            .resource, .references, .id, .name, .slot, .form_association, .form_past_names, .form_owner => true,
            // The type's own take no such attribute: the caller has asked them (`TypeSteps.takes`).
            .element_type => true,
            .background, .event_handler, .style => false,
            .installed => for (entries.read().attributes.slice()) |entry| {
                if (@as(*const anyopaque, @ptrCast(entry.steps.change)) != step.run) continue;
                if (entry.steps.in_document_alone) break true;
                const acts = entry.steps.acts_on_copy orelse break false;
                break !acts(copies, value);
            } else false,
        };
        if (!idle) std.debug.panic("a clone skipped the attribute change steps of \"{s}\", which has one that can act on a copy: {s}", .{ name.local_name, @tagName(step.kind) });
    }
}

/// A test's swap of the steps tables for empty ones, whose own steps it may
/// install until the returned guard's `restore()` (Hook.overrideForTest;
/// global_settings.zig's shape). Lane nd2 batch 2's red test needs a step
/// that runs before another and changes the element, which no installed
/// step does today.
pub fn overrideForTest() @TypeOf(entries).Override {
    return entries.overrideForTest(.{ .searched = if (audits) entries.get().searched else {} });
}

/// Install once, at process start, for an ATTRIBUTE local name on every
/// element in `namespace`. The strings live for the process. Idempotent per
/// change step: installing the same `steps.change` again for the same
/// (namespace, attribute) updates its reader; a different change step is
/// another owner's, and both run. One key's owners are kept adjacent, in
/// the order they came.
pub fn installForAttribute(namespace: []const u8, attribute_local_name: []const u8, steps: AttributeSteps) void {
    const tables = entries.installing();
    var last_of_key: ?usize = null;
    for (tables.attributes.mutableSlice(), 0..) |*entry, index| {
        if (!std.mem.eql(u8, entry.attribute, attribute_local_name) or !std.mem.eql(u8, entry.element_namespace, namespace)) continue;
        if (entry.steps.change == steps.change) {
            if (!std.meta.eql(entry.steps, steps)) entry.steps = steps;
            return;
        }
        last_of_key = index;
    }
    tables.attributes.append(.{ .element_namespace = namespace, .namespace = element_name.namespaceOf(namespace), .attribute = attribute_local_name, .steps = steps });
    // Another owner's steps for the key: move the new entry right after them.
    if (last_of_key) |index| {
        const all = tables.attributes.mutableSlice();
        std.mem.rotate(AttributeEntry, all[index + 1 ..], all.len - index - 2);
    }
    tables.index();
}

/// Run the steps installed for the changed attribute `key` names, on an
/// element in `element_namespace` (whose URI is `element_uri`) whose node
/// document has the facts `seen` (null: a document freed under it, whose
/// facts nobody knows). A step that needs another fact is skipped
/// (`AttributeSteps.only_where`).
pub inline fn runForAttribute(
    element: *runtime.Instance,
    element_namespace: Namespace,
    element_uri: ?[]const u8,
    seen: ?DocumentBits,
    key: Key,
    local_name: []const u8,
    old_value: ?[]const u8,
    value: ?[]const u8,
    namespace: ?[]const u8,
    audit: *Audit,
) void {
    const tables = entries.read();
    var bits = tables.entriesOf(key);
    while (bits != 0) : (bits &= bits - 1) {
        const entry = &tables.attributes.slice()[@ctz(bits)];
        if (!entry.takes(element_namespace, element_uri)) continue;
        audit.ran(.installed, @ptrCast(entry.steps.change));
        if (seen) |facts| if (entry.steps.onlyWhere() & (factsOf(facts) | any_document) == 0) continue;
        entry.steps.change(element, local_name, old_value, value, namespace);
    }
}

/// Run the quiet steps installed for the attribute `key` names, in no namespace, on `element`'s namespace: for a direct
/// writer's change, where every other step of the name has nothing to do (`mayTell`).
pub noinline fn runQuiet(element: *runtime.Instance, name: *const element_name.ElementName, key: Key, local_name: []const u8, old_value: ?[]const u8, value: ?[]const u8, audit: *Audit) void {
    const tables = entries.read();
    var bits = tables.entriesOf(key);
    while (bits != 0) : (bits &= bits - 1) {
        const entry = &tables.attributes.slice()[@ctz(bits)];
        if (!entry.steps.quiet or !entry.takes(name.namespace, name.namespace_uri)) continue;
        audit.ran(.installed, @ptrCast(entry.steps.change));
        entry.steps.change(element, local_name, old_value, value, null);
    }
}

/// Debug: account in `audit` for the steps that the search finds for a change that tells nobody and that have nothing
/// to do there, as `mayTell` and `TypeSteps.takes` answered: those installed for the attribute `key` names on `element`
/// that need a fact its document has not, those of its type (`type_steps`) when they are for other attributes, the
/// form steps of `own`, where no owner is kept, and its `name` step of an element that no tree scope finds by it. Any other the search
/// finds fails the change (`Audit.end`).
pub inline fn auditIdle(audit: *Audit, own: OwnSteps, element: *const element_name.ElementName, type_steps: ?TypeSteps, key: Key) void {
    if (!audits) return;
    const tables = entries.read();
    var bits = tables.entriesOf(key);
    while (bits != 0) : (bits &= bits - 1) {
        const entry = &tables.attributes.slice()[@ctz(bits)];
        if (entry.takes(element.namespace, element.namespace_uri) and !entry.steps.quiet and entry.steps.onlyWhere() != any_document) audit.ran(.installed, @ptrCast(entry.steps.change));
    }
    // (Those that are for it are quiet, and the writer's to run: `TypeSteps.quiet`.)
    if (type_steps) |*steps| if (!steps.takes(key) or steps.quiet != null) audit.ran(.element_type, @ptrCast(steps.run));
    if (own.form_past_names) audit.ran(.form_past_names, null);
    if (own.form_owner) audit.ran(.form_owner, null);
    if (own.name and element.named_type == .other) audit.ran(.name, null);
}

/// Read the private value installed beside an attribute's change step.
/// Borrowed until its next change: callers copy anything they keep.
pub fn readForAttribute(element: *runtime.Instance, element_namespace: []const u8, local_name: []const u8) ?[]const u8 {
    const id = attribute_names.staticLocalId(local_name) orelse return null;
    const tables = entries.read();
    const namespace = element_name.namespaceOf(element_namespace);
    var bits = tables.by_name[@backingInt(id)];
    while (bits != 0) : (bits &= bits - 1) {
        const entry = &tables.attributes.slice()[@ctz(bits)];
        if (!entry.takes(namespace, element_namespace)) continue;
        const read = entry.steps.read orelse return null;
        return read(element);
    }
    return null;
}

// ============================================================================
// Debug: the search by strings this replaced
// ============================================================================

/// Whether each change is checked against the search. Until the round after
/// lane ins653's third ([ruling ins653-27] 5): then `Audit`, `Searched`,
/// `install` and `installForSvgElement` go, with their calls in the impls.
pub const audits = builtin.mode == .debug;

/// Every element type's steps, keyed by the element's local name in the HTML
/// or the SVG namespace.
const Searched = struct {
    const Entry = struct { element: []const u8, steps: *const anyopaque };
    html: hook.List(Entry, 32) = .empty,
    svg: hook.List(Entry, 8) = .empty,

    fn put(list: anytype, element: []const u8, steps: *const anyopaque) void {
        for (list.mutableSlice()) |*entry| {
            if (!std.mem.eql(u8, entry.element, element)) continue;
            // The same steps again write nothing (hook.zig, Hook.install).
            if (entry.steps != steps) entry.steps = steps;
            return;
        }
        list.append(.{ .element = element, .steps = steps });
    }
};

/// Tell the search that HTML elements named `element` have `steps`: the ones
/// their type declares (`node_steps.Steps.attribute_changed`). Nothing in a
/// release build.
pub fn install(element: []const u8, steps: TypeSteps) void {
    if (audits) Searched.put(&entries.installing().searched.html, element, @ptrCast(steps.run));
}

/// `install`, for SVG elements named `element`.
pub fn installForSvgElement(element: []const u8, steps: TypeSteps) void {
    if (audits) Searched.put(&entries.installing().searched.svg, element, @ptrCast(steps.run));
}

/// One change's steps as the search by strings finds them, and the steps
/// that ran: `begin` before the first, `ran` at each, `end` after the last.
/// Nothing in a release build.
pub const Audit = struct {
    const Kind = enum { background, resource, references, id, name, slot, event_handler, style, installed, element_type, form_association, form_past_names, form_owner };
    const Step = struct {
        kind: Kind,
        /// The function, for the two kinds an owner installs.
        run: ?*const anyopaque = null,
    };
    const List = if (audits) struct {
        steps: [16]Step = undefined,
        len: u8 = 0,

        fn add(self: *@This(), step: Step) void {
            if (self.len == self.steps.len) invariant.fail(@src(), "one attribute change has more steps than the audit holds");
            self.steps[self.len] = step;
            self.len += 1;
        }

        pub fn slice(self: *const @This()) []const Step {
            return self.steps[0..self.len];
        }
    } else struct {};

    expected: List = .{},
    did: List = .{},
    /// Whether the element has a name to search its type's steps by. Every
    /// element of a page has one; a unit test's own `init` of an element type
    /// gives none, and its vtable still says its steps.
    named: if (audits) bool else void = if (audits) true else {},

    /// The search: every rule as it was written over strings, in the order
    /// its step runs. `element` is the element's name record.
    pub fn begin(element: *const element_name.ElementName, namespace: ?[]const u8, local_name: []const u8) Audit {
        var self: Audit = .{};
        if (!audits) return self;
        const eql = std.mem.eql;
        const plain = namespace == null;
        self.named = element.local_name.len > 0;
        const list = &self.expected;
        if (plain and eql(u8, local_name, "background")) list.add(.{ .kind = .background });
        if (plain and @import("style/resource_loading.zig").canCarryResource(local_name)) list.add(.{ .kind = .resource });
        const references = @import("element_references.zig").array_attributes;
        const reference = eql(u8, local_name, "aria-activedescendant") or eql(u8, local_name, "popovertarget") or inline for (references) |name| {
            if (eql(u8, local_name, name)) break true;
        } else false;
        if (plain and reference) list.add(.{ .kind = .references });
        if (plain and eql(u8, local_name, "id")) list.add(.{ .kind = .id });
        if (plain and eql(u8, local_name, "name")) list.add(.{ .kind = .name });
        if (plain and eql(u8, local_name, "slot")) list.add(.{ .kind = .slot });
        // Element fails its build for a handler's name that is not static.
        if (plain and local_name.len > 2 and std.mem.startsWith(u8, local_name, "on") and attribute_names.staticLocalId(local_name) != null) list.add(.{ .kind = .event_handler });
        if (plain and eql(u8, local_name, "style")) list.add(.{ .kind = .style });
        const tables = entries.read();
        for (tables.attributes.slice()) |entry| {
            if (!eql(u8, entry.attribute, local_name) or !eql(u8, entry.element_namespace, element.namespace_uri orelse continue)) continue;
            if (plain or entry.steps.namespaced) list.add(.{ .kind = .installed, .run = @ptrCast(entry.steps.change) });
        }
        const types = if (eql(u8, element.namespace_uri orelse "", svg_uri))
            tables.searched.svg.slice()
        else if (plain and eql(u8, element.namespace_uri orelse "", html_uri))
            tables.searched.html.slice()
        else
            &.{};
        for (types) |entry| {
            if (eql(u8, entry.element, element.local_name)) list.add(.{ .kind = .element_type, .run = entry.steps });
        }
        if (plain and eql(u8, local_name, "form")) list.add(.{ .kind = .form_association });
        if (plain and (eql(u8, local_name, "form") or eql(u8, local_name, "id"))) list.add(.{ .kind = .form_past_names });
        if (plain and (eql(u8, local_name, "form") or eql(u8, local_name, "id") or eql(u8, local_name, "disabled"))) list.add(.{ .kind = .form_owner });
        return self;
    }

    pub inline fn ran(self: *Audit, kind: Kind, run: ?*const anyopaque) void {
        if (!audits) return;
        if (kind == .element_type and !self.named) return;
        self.did.add(.{ .kind = kind, .run = run });
    }

    /// Fail unless what ran is what the search found, in its order.
    pub inline fn end(self: *const Audit) void {
        if (!audits) return;
        if (self.disagreement()) |at| {
            const wanted = self.expected.slice();
            const did = self.did.slice();
            std.debug.panic("an attribute change's steps are not the ones the search by name finds: step {d} should be {s} and was {s} ({d} of {d} ran)", .{
                at,
                if (at < wanted.len) @tagName(wanted[at].kind) else "none",
                if (at < did.len) @tagName(did[at].kind) else "none",
                did.len,
                wanted.len,
            });
        }
    }

    /// The first step at which what ran differs from what the search found.
    fn disagreement(self: *const Audit) ?usize {
        const wanted = self.expected.slice();
        const did = self.did.slice();
        for (0..@max(wanted.len, did.len)) |i| {
            if (i >= wanted.len or i >= did.len or !std.meta.eql(wanted[i], did[i])) return i;
        }
        return null;
    }
};

const html_uri = "http://www.w3.org/1999/xhtml";
const svg_uri = "http://www.w3.org/2000/svg";

// ============================================================================
// Tests
// ============================================================================
/// The steps installed for `name` on an element in the namespace `uri`, run as Element runs them.
fn runNamed(element: *runtime.Instance, uri: []const u8, name: []const u8, namespace: ?[]const u8) void {
    const key: Key = .{
        .index = if (attribute_names.staticLocalId(name)) |id| @intCast(@backingInt(id)) else Key.unknown,
        .namespaced = namespace != null,
    };
    var audit: Audit = .{};
    runForAttribute(element, element_name.namespaceOf(uri), uri, null, key, name, null, "value", namespace, &audit);
}

test "attribute steps dispatch by attribute then element namespace, with an independent reader" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var calls: usize = 0;
        fn steps(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            calls += 1;
        }
        fn read(_: *runtime.Instance) []const u8 {
            return "private slot";
        }
    };
    Test.calls = 0;
    installForAttribute("urn:a", "nonce", .{ .change = &Test.steps, .read = &Test.read });
    installForAttribute("urn:a", "nonce", .{ .change = &Test.steps, .read = &Test.read });
    try std.testing.expectEqual(@as(usize, 1), entries.get().attributes.len);
    // Never dereferenced: the steps ignore the element.
    var element: runtime.Instance = undefined;
    runNamed(&element, "urn:a", "nonce", null);
    runNamed(&element, "urn:a", "class", null);
    runNamed(&element, "urn:a", "data-x", null);
    runNamed(&element, "urn:b", "nonce", null);
    // A step that did not ask for attributes in a namespace is not called for one.
    runNamed(&element, "urn:a", "nonce", "urn:n");
    try std.testing.expectEqual(@as(usize, 1), Test.calls);
    try std.testing.expectEqualStrings("private slot", readForAttribute(&element, "urn:a", "nonce").?);
    try std.testing.expect(readForAttribute(&element, "urn:b", "nonce") == null);
    try std.testing.expect(readForAttribute(&element, "urn:a", "data-x") == null);
}

test "a step that needs a fact of the document is skipped where the document has it not, and says so" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var calls: usize = 0;
        fn steps(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            calls += 1;
        }
    };
    Test.calls = 0;
    const id = comptime attribute_names.comptimeLocalId("id");
    const class = comptime attribute_names.comptimeLocalId("class");
    const none: DocumentBits = .{};
    const linked: DocumentBits = .{ .expect_links_seen = true };
    const forms: DocumentBits = .{ .form_owners_seen = true };
    // Element's own: an ID's form steps where an owner is kept, a class's and a slot's nowhere, a style's everywhere.
    const html = &element_name.ElementName.initStatic(html_uri, "div");
    const other = &element_name.unnamed;
    try std.testing.expect(!mayTell(id, html, none) and mayTell(id, html, forms) and !mayTell(class, html, forms));
    try std.testing.expect(!mayTell(comptime attribute_names.comptimeLocalId("slot"), html, .{ .form_owners_seen = true, .shadow_trees_seen = true }));
    inline for (.{ "style", "onclick", "aria-labelledby", "background", "form", "headingoffset", "headingreset" }) |name| {
        try std.testing.expect(mayTell(comptime attribute_names.comptimeLocalId(name), html, none));
    }
    // A name's for the five kinds of element that a tree scope finds by it.
    inline for (.{ "embed", "form", "iframe", "img", "object", "input", "a", "div" }, .{ true, true, true, true, true, false, false, false }) |tag, told| {
        try std.testing.expectEqual(told, mayTell(comptime attribute_names.comptimeLocalId("name"), &comptime element_name.ElementName.initStatic(html_uri, tag), forms));
    }
    try std.testing.expect(!mayTell(comptime attribute_names.comptimeLocalId("disabled"), html, none));
    // An installed one's: where its fact is, or everywhere, and for an HTML element where the step is HTML's.
    installForAttribute("urn:a", "id", .{ .change = &Test.steps, .only_where = .{ .expect_links_seen = true } });
    try std.testing.expect(!mayTell(id, other, none) and mayTell(id, other, linked) and mayTell(id, other, forms));
    try std.testing.expect(!mayTell(id, html, linked) and mayTell(id, html, forms));
    installForAttribute("urn:a", "class", .{ .change = &Test.steps });
    try std.testing.expect(mayTell(class, other, none) and !mayTell(class, html, none));
    installForAttribute(html_uri, "class", .{ .change = &Test.steps });
    try std.testing.expect(mayTell(class, html, none));
    // Never dereferenced: the steps ignore the element.
    var element: runtime.Instance = undefined;
    var audit: Audit = .{};
    const key: Key = .{ .index = @intCast(@backingInt(id)), .namespaced = false };
    runForAttribute(&element, element_name.namespaceOf("urn:a"), "urn:a", none, key, "id", null, "a", null, &audit);
    try std.testing.expectEqual(@as(usize, 0), Test.calls);
    runForAttribute(&element, element_name.namespaceOf("urn:a"), "urn:a", linked, key, "id", null, "a", null, &audit);
    runForAttribute(&element, element_name.namespaceOf("urn:a"), "urn:a", null, key, "id", null, "a", null, &audit);
    try std.testing.expectEqual(@as(usize, 2), Test.calls);
}

test "a quiet step is no answer to whether anybody is told, and is a direct writer's to run" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var calls: usize = 0;
        var last: ?[]const u8 = null;
        fn quiet(_: *runtime.Instance, _: []const u8, _: ?[]const u8, value: ?[]const u8, _: ?[]const u8) void {
            calls += 1;
            last = value;
        }
        fn loads(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            unreachable;
        }
    };
    Test.calls = 0;
    const href = comptime attribute_names.comptimeLocalId("href");
    const key: Key = .inNoNamespace(href);
    const html = &element_name.ElementName.initStatic(html_uri, "a");
    const svg = &element_name.ElementName.initStatic(svg_uri, "a");
    // The name says that it has one, and no step of Element's.
    try std.testing.expect(key.own().installed_quiet and !key.own().any());
    installForAttribute(html_uri, "href", .{ .change = &Test.quiet, .quiet = true });
    try std.testing.expect(!mayTell(href, html, .{}) and !mayTell(href, svg, .{}));
    installForAttribute(svg_uri, "href", .{ .change = &Test.loads, .namespaced = true });
    try std.testing.expect(!mayTell(href, html, .{}) and mayTell(href, svg, .{}));
    // Never dereferenced: the steps ignore the element.
    var element: runtime.Instance = undefined;
    var audit = Audit.begin(html, null, "href");
    runQuiet(&element, html, key, "href", null, "/x", &audit);
    if (audits) auditIdle(&audit, key.own(), html, null, key);
    audit.end();
    try std.testing.expect(Test.calls == 1 and std.mem.eql(u8, Test.last.?, "/x"));
    // Whoever tells the others runs it among them, once.
    runForAttribute(&element, .html, html_uri, .{}, key, "href", "/x", null, null, &audit);
    try std.testing.expect(Test.calls == 2 and Test.last == null);
}

test "two owners' steps for one (namespace, attribute) both run in order, each installed once" {
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        var order: [8]u8 = undefined;
        var len: usize = 0;
        fn one(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            order[len] = '1';
            len += 1;
        }
        fn two(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {
            order[len] = '2';
            len += 1;
        }
    };
    Test.len = 0;
    installForAttribute("urn:a", "href", .{ .change = &Test.one });
    installForAttribute("urn:a", "nonce", .{ .change = &Test.one });
    installForAttribute("urn:a", "href", .{ .change = &Test.two, .namespaced = true });
    installForAttribute("urn:a", "href", .{ .change = &Test.one });
    try std.testing.expectEqual(@as(usize, 3), entries.get().attributes.len);
    // The key's owners are adjacent, the other key after them.
    try std.testing.expectEqualStrings("href", entries.get().attributes.slice()[1].attribute);
    try std.testing.expectEqualStrings("nonce", entries.get().attributes.slice()[2].attribute);
    var element: runtime.Instance = undefined;
    runNamed(&element, "urn:a", "href", null);
    try std.testing.expectEqualStrings("12", Test.order[0..Test.len]);
    // In a namespace, only the owner that takes one.
    runNamed(&element, "urn:a", "href", "urn:n");
    try std.testing.expectEqualStrings("122", Test.order[0..Test.len]);
}

test "the comparison with the search by name covers which steps ran and their order" {
    if (!audits) return error.SkipZigTest;
    const override = entries.overrideForTest(.{});
    defer override.restore();
    const Test = struct {
        fn of_type(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {}
        fn of_name(_: *runtime.Instance, _: []const u8, _: ?[]const u8, _: ?[]const u8, _: ?[]const u8) void {}
    };
    const steps: TypeSteps = .ofEvery(Test.of_type);
    install("x-test", steps);
    install("x-test", steps);
    installForSvgElement("x-test", steps);
    installForAttribute(html_uri, "id", .{ .change = &Test.of_name });
    try std.testing.expectEqual(@as(usize, 1), entries.get().searched.html.len);
    const element: element_name.ElementName = .{ .namespace_uri = html_uri, .prefix = null, .local_name = "x-test", .qualified_name = "x-test", .qualified_name_upper = "X-TEST", .namespace = .html, .is_static = false, .of_forms = true, .number = 0 };
    var svg_element = element;
    svg_element.namespace_uri = svg_uri;

    const Kind = Audit.Kind;
    const wanted = [_]Kind{ .id, .installed, .element_type, .form_past_names, .form_owner };
    var audit = Audit.begin(&element, null, "id");
    for (audit.expected.slice(), wanted) |step, kind| try std.testing.expectEqual(kind, step.kind);
    try std.testing.expectEqual(wanted.len, audit.expected.slice().len);
    audit.ran(.id, null);
    audit.ran(.installed, &Test.of_name);
    audit.ran(.element_type, @ptrCast(steps.run));
    audit.ran(.form_past_names, null);
    // One step short, then complete.
    try std.testing.expectEqual(@as(?usize, 4), audit.disagreement());
    audit.ran(.form_owner, null);
    try std.testing.expectEqual(@as(?usize, null), audit.disagreement());
    // One too many.
    audit.ran(.style, null);
    try std.testing.expectEqual(@as(?usize, 5), audit.disagreement());

    // The same steps in another order, and another function in a step's place.
    var swapped = Audit.begin(&element, null, "id");
    swapped.ran(.installed, &Test.of_name);
    swapped.ran(.id, null);
    try std.testing.expectEqual(@as(?usize, 0), swapped.disagreement());
    var other = Audit.begin(&element, null, "title");
    other.ran(.element_type, &Test.of_name);
    try std.testing.expectEqual(@as(?usize, 0), other.disagreement());

    // In a namespace: nothing for an HTML element, the type's own for an SVG one.
    try std.testing.expectEqual(@as(usize, 0), Audit.begin(&element, "urn:n", "id").expected.slice().len);
    try std.testing.expectEqual(@as(usize, 1), Audit.begin(&svg_element, "urn:n", "id").expected.slice().len);
}
