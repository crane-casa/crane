//! DOM 4.2.10.2 HTMLCollection: elements of a tree in its order that a page reads by number and by name, always live.
//!
//! Each is rooted at a node (`What` says which of them it is of): an element's `children`; a table's bodies, rows and cells, which have
//! no instance where the page has them, as `children` has none (`kept_children`, `kept_rows`); a node's getElementsByTagName(),
//! -TagNameNS() and -ClassName(); a document's images, forms, links, scripts and named elements; a form's or a fieldset's `elements`; a
//! select's options. It is filled by its first read, and again by the first one after a change that can touch it: an element that came or
//! went, or another value of an attribute that it asks its elements for (`Stands`; dom.list_watch).

const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const invariant = @import("invariant");
const engine = @import("engine");
const dom = @import("dom");
const live_collections = dom.live_collections;
const kept_lists = dom.kept_lists;
const name_answers = dom.name_answers;
const NodeBase = dom.NodeBase;
const Link = live_collections.Link;
const KeptName = kept_lists.KeptName;
const builtin = @import("builtin");
const debug_checks = builtin.mode == .debug;

pub const State = interfaces.HTMLCollection.State;
const Own = runtime.OwnState(State, InternalState);

pub const ImplError = error{
    NotImplemented,
    InvalidState,
    OutOfMemory,
};

pub const InternalState = struct {
    /// In the collection's own State (runtime.OwnState): a page asks for a list of each element that it makes or comes to, reads it once
    /// and drops it (jQuery's `$(row).find('.cell')`), and each block beside the State was one more to make and to give back.
    pub const embedded_in_state = true;

    /// The collection itself, which a read that is given its State alone needs to fill it.
    collection: *runtime.Instance,
    /// The node it is rooted at, which it HOLDS (refcount design 5h; WebKit's collections keep `Ref<ContainerNode> m_ownerNode`, Blink's
    /// LiveNodeListBase a traced `Member<ContainerNode> owner_node_`): one counted reference for its life, and its wrapper keeps the
    /// node's opaque root (`live_collections.root_slot`). Script that keeps only `root.getElementsByClassName('x')` keeps the root and
    /// its tree. None for a collection that is empty for good.
    root: dom.node_holds.NodeMemberHold = .{},
    what: What = .nothing,
    /// Nothing of a node's `children`, which the node finds by itself (`Elements`, `childNames`).
    found: live_collections.Found = .{},

    /// runtime.VTable.trace_held_nodes (the wrapper redesign's P6, design
    /// 4.4 "Holders"): the root, in the collector's atomic pause (Blink's
    /// LiveNodeListBase traces owner_node_). Its members are found again in
    /// the root's tree on every read: not held, not traced.
    pub fn traceHeldNodes(instance: *runtime.Instance, tracer: *engine.Tracer) void {
        const self = Own.get(instance) orelse return;
        self.root.trace(tracer);
    }

    /// runtime.VTable.ends_plainly: a collection with no block of its own. An element's `children` are kept by the element, which is told
    /// of their end.
    pub fn endsPlainly(state: anytype) bool {
        comptime {
            runtime.endKnowsFields(@TypeOf(state.own), &.{"length"});
            runtime.endKnowsFields(InternalState, &.{ "collection", "root", "what", "found" });
        }
        const self: *const InternalState = &state._embedded;
        return self.what != .children and self.what.outsideBytes() == 0 and self.found.isInPlace() and
            dom.node_holds.NodeMemberHold.may_end_plainly;
    }

    pub fn letGo(state: anytype, queue: ?*runtime.gc.DeferredTeardown) void {
        const internal: *InternalState = &state._embedded;
        // Before its root, which may be its document's last hold.
        internal.found.endStanding();
        internal.root.letGo(queue);
    }
};

/// Which of its document's numbers a list's elements stand by, and what it asks them for.
const Stands = struct {
    by: live_collections.Seen.Number,
    asks: dom.list_watch.Asks = .{},

    fn of(what: *const What, by_name: bool) Stands {
        var asks: dom.list_watch.Asks = switch (what.*) {
            // What a form holds has a number of its own (dom.form_watch).
            .controls => return .{ .by = .forms },
            // Which elements have a document's name is asked of its maps, by more than their attributes (dom.tree_ordered_map).
            .named => return .{ .by = .tree },
            .class_names => |*names| classed: {
                var room: KeptName.Room = undefined;
                break :classed .{ .of = .{ .class = true }, .classes = dom.list_watch.classBits(names.bytes(&room)) };
            },
            .document => |filter| .{ .of = .{ .any_href = filter == .links, .any_name = filter == .anchors } },
            .nothing, .children, .every, .qualified_name, .html_qualified_name, .in_namespace, .options, .table => .{},
        };
        if (by_name) {
            asks.of.id = true;
            asks.of.name = true;
        }
        return .{ .by = if (asks.of.any()) .attributes else .elements, .asks = asks };
    }

    /// What `found` is given from here on, `what` of `node`, stands so. False when nothing says how long.
    fn begin(found: *live_collections.Found, what: *const What, node: *const NodeBase) bool {
        const stands: Stands = .of(what, found.by_name);
        return found.begin(stands.by, node, stands.asks);
    }

    /// Script asks for the elements by their names, for the first time or again: what was found stands until a change of an ID or a name too.
    /// False when nothing says how long.
    inline fn withNames(found: *live_collections.Found, what: *const What, node: *const NodeBase) bool {
        return found.by_name or beginNames(found, what, node);
    }

    noinline fn beginNames(found: *live_collections.Found, what: *const What, node: *const NodeBase) bool {
        found.by_name = true;
        return switch (found.by) {
            // These two move with a name too.
            .tree, .forms => true,
            // (What stands by nothing is filled again at the next read.)
            .elements, .attributes => found.seen.key == 0 or begin(found, what, node),
        };
    }
};

/// Which elements of its root's tree a collection is of.
const What = union(enum) {
    /// None, ever: getElementsByClassName('')'s.
    nothing,
    /// An element's, a document's or a fragment's `children`.
    children,
    /// DOM 4.2.6 "the list of elements with qualified name", of "*", and "with namespace and local name", of "*" and "*": which of the two
    /// was asked, whose lists are two.
    every: kept_lists.Kind,
    /// ... in a document that is no HTML document: the name as it is.
    qualified_name: KeptName,
    /// ... in an HTML document: an HTML element's name is compared with this one in ASCII lowercase, any other's as it is. Which it is was
    /// read as the collection was made, as the steps read it: one made in an HTML document keeps to that after its root has gone to an XML
    /// one (dom/nodes/Element-getElementsByTagName-change-document-HTMLNess.html).
    html_qualified_name: KeptName,
    /// DOM 4.2.6 "the list of elements with namespace and local name", but of "*" and "*".
    in_namespace: *InNamespace,
    /// DOM 4.2.6 "the list of elements with class names", as they were given: the pieces between ASCII whitespace, a second one of a
    /// class changes nothing.
    class_names: KeptName,
    /// HTML 3.1.5: a document's images, embeds, links, forms, scripts, anchors.
    document: live_collections.DocumentFilter,
    /// HTML 3.1.7 and 7.2.2.3: a document's named elements, or its Window's named objects, of one name.
    named: *Named,
    /// HTML 4.10.3 and 4.10.15.
    controls: enum { of_form, of_fieldset },
    /// HTML 4.10.7. Which of them are selected is no fact of the tree.
    options: enum { all, selected },
    /// HTML 4.9.
    table: live_collections.TableFilter,

    const InNamespace = struct {
        /// None: any. (A namespace that is null is the empty one's text.)
        namespace: ?[]const u8,
        /// None: any.
        local_name: ?[]const u8,

        pub fn matches(self: *const InNamespace, name: *const dom.element_name.ElementName) bool {
            if (self.namespace) |wanted| if (!std.mem.eql(u8, name.namespace_uri orelse "", wanted)) return false;
            return if (self.local_name) |wanted| std.mem.eql(u8, name.local_name, wanted) else true;
        }
    };

    const Named = struct { name: []const u8, kind: live_collections.NamedKind };

    /// Whether it is found by one walk of the elements below its root, in tree order, which can stop and go on.
    fn isWalked(self: *const What) bool {
        return switch (self.*) {
            .every, .qualified_name, .html_qualified_name, .in_namespace, .class_names, .document => true,
            .nothing, .children, .named, .controls, .options, .table => false,
        };
    }

    fn deinit(self: *What, allocator: std.mem.Allocator) void {
        switch (self.*) {
            .qualified_name, .html_qualified_name, .class_names => |*name| name.deinit(allocator),
            .in_namespace => |of| {
                if (of.namespace) |namespace| allocator.free(namespace);
                if (of.local_name) |name| allocator.free(name);
                allocator.destroy(of);
            },
            .named => |of| {
                allocator.free(of.name);
                allocator.destroy(of);
            },
            else => {},
        }
        self.* = .nothing;
    }

    /// What the collection keeps beside its State for this, which the collector is told with its wrapper (the V8 adapter's
    /// interface_bindings `StateBlock.outside`).
    pub fn outsideBytes(self: *const What) usize {
        return switch (self.*) {
            .qualified_name, .html_qualified_name, .class_names => |*name| name.outsideBytes(),
            .in_namespace => |of| @sizeOf(InNamespace) + lengthOf(of.namespace) + lengthOf(of.local_name),
            .named => |of| @sizeOf(Named) + of.name.len,
            else => 0,
        };
    }

    fn lengthOf(text: ?[]const u8) usize {
        return if (text) |given| given.len else 0;
    }
};

pub fn initOwn(collection: *runtime.Instance, _: std.mem.Allocator, comptime StateType: type, _: anytype) !void {
    Own.createFor(StateType, collection).* = .{ .collection = collection };
}

pub fn deinitOwn(collection: *runtime.Instance) void {
    const internal = Own.get(collection) orelse return;
    const allocator = runtime.allocatorOf(collection);
    // An element's children are kept raw in its rare data; it lets go of them now, while they still hold the element - the next read makes
    // others (WebKit's ~HTMLCollection removes its cache entry). Ones that no script saw are freed while their element lives
    // (dom.same_object_cache `keepCollection`).
    if (internal.what == .children) if (internal.root.get()) |owner| dom.same_object_cache.collectionFreed(owner, collection);
    internal.found.endStanding();
    internal.root.release(collection, live_collections.root_slot);
    internal.what.deinit(allocator);
    internal.found.deinit(allocator);
    Own.remove(collection);
}

// ============================================================================
// What a collection is made (dom.live_collections)
// ============================================================================

/// The hooks this type owns (src/dom), installed once, at process start,
/// by crane.Process through the generated interface (docs/instances.md).
pub fn installHooks() void {
    // Other impls make a collection live through dom.live_collections.
    live_collections.install(.{
        .element_children = &makeElementChildren,
        .by_argument = &makeByArgument,
        .is_of = &isOf,
        .document_elements = &makeDocumentElements,
        .form_controls = &makeFormControls,
        .select_options = &makeSelectOptions,
        .table = &makeTable,
        .root = &liveRoot,
        .named_items = &makeNamedItems,
    });
}

/// Make `collection`, just made and empty, the one of `what` below `root`: DOM's "a collection ... is live, it reflects changes to its
/// root". It is filled when it is read.
fn root(collection: *runtime.Instance, node: *runtime.Instance, what: What) void {
    const internal = Own.get(collection) orelse return;
    internal.what = what;
    internal.root.take(collection, node, live_collections.root_slot);
}

/// `children` (DOM 4.2.6 ParentNode): "an HTMLCollection collection rooted at this matching only element children".
fn makeElementChildren(collection: *runtime.Instance, node: *runtime.Instance) void {
    root(collection, node, .children);
}

/// HTML 3.1.5 document tree accessors: the generated SameObject cache owns the document-to-list edge; the collection holds the document.
fn makeDocumentElements(collection: *runtime.Instance, document: *runtime.Instance, filter: live_collections.DocumentFilter) void {
    root(collection, document, .{ .document = filter });
}

fn makeFormControls(collection: *runtime.Instance, node: *runtime.Instance, fieldset: bool) void {
    root(collection, node, .{ .controls = if (fieldset) .of_fieldset else .of_form });
}

fn makeSelectOptions(collection: *runtime.Instance, select: *runtime.Instance, selected_only: bool) void {
    root(collection, select, .{ .options = if (selected_only) .selected else .all });
}

fn makeTable(collection: *runtime.Instance, node: *runtime.Instance, filter: live_collections.TableFilter) void {
    root(collection, node, .{ .table = filter });
}

/// domindex1: HTML 3.1.7 / 7.2.2.3 step 4's collection, "rooted at the
/// Document node, whose filter matches only named elements [objects] with the
/// name name".
fn makeNamedItems(collection: *runtime.Instance, document: *runtime.Instance, kind: live_collections.NamedKind, name: []const u8) error{OutOfMemory}!void {
    const allocator = runtime.allocatorOf(collection);
    const named = try allocator.create(What.Named);
    errdefer allocator.destroy(named);
    named.* = .{ .name = try allocator.dupe(u8, name), .kind = kind };
    root(collection, document, .{ .named = named });
}

/// One of DOM 4.2.6's lists by argument.
fn makeByArgument(collection: *runtime.Instance, asked: *const kept_lists.Asked) error{OutOfMemory}!void {
    const allocator = runtime.allocatorOf(collection);
    const any_name = std.mem.eql(u8, asked.name.bytes, "*");
    const what: What = switch (asked.kind) {
        .class_names => .{ .class_names = try .init(allocator, asked.name) },
        // "The list of elements with qualified name qualifiedName":
        // 1. "If qualifiedName is U+002A (*), then return an HTMLCollection rooted at root, whose filter matches only descendant elements."
        // 2. "Otherwise, if root's node document is an HTML document" - what an HTML element's name is compared with is lowercase.
        // 3. "Otherwise ... whose qualified name is qualifiedName."
        .qualified_name => if (any_name) .{ .every = asked.kind } else if (inHtmlDocument(asked.root))
            .{ .html_qualified_name = try .init(allocator, asked.name) }
        else
            .{ .qualified_name = try .init(allocator, asked.name) },
        // "The list of elements with namespace namespace and local name localName", whose step 1, "If namespace is the empty string, then
        // set it to null", is in the question (`Asked.namespace`).
        .namespace_local_name => named: {
            const any_namespace = if (asked.namespace) |namespace| std.mem.eql(u8, namespace, "*") else false;
            // 2.
            if (any_namespace and any_name) break :named .{ .every = asked.kind };
            const of = try allocator.create(What.InNamespace);
            errdefer allocator.destroy(of);
            // 3., 4. and 5.
            const namespace = if (any_namespace) null else try allocator.dupe(u8, asked.namespace orelse "");
            errdefer if (namespace) |one| allocator.free(one);
            of.* = .{ .namespace = namespace, .local_name = if (any_name) null else try allocator.dupe(u8, asked.name.bytes) };
            break :named .{ .in_namespace = of };
        },
        .elements_by_name => invariant.fail(@src(), "getElementsByName() makes a NodeList"),
    };
    root(collection, asked.instance, what);
}

/// Whether `collection` is the one of what is asked (dom.kept_lists, which has found it by a hash of that). One of an heir of
/// HTMLCollection's is none.
fn isOf(collection: *const runtime.Instance, asked: *const kept_lists.Asked) bool {
    if (collection.vtable != &interfaces.HTMLCollection.vtable) return false;
    const internal = Own.ofState(@ptrCast(@alignCast(collection.state))) orelse return false;
    if (internal.root.hold.node != asked.instance) return false;
    return switch (internal.what) {
        .class_names => |*name| asked.kind == .class_names and name.is(asked.name),
        .qualified_name, .html_qualified_name => |*name| asked.kind == .qualified_name and name.is(asked.name),
        .every => |kind| asked.kind == kind and std.mem.eql(u8, asked.name.bytes, "*") and
            (kind != .namespace_local_name or std.mem.eql(u8, asked.namespace orelse "", "*")),
        .in_namespace => |of| asked.kind == .namespace_local_name and
            sameOrAny(of.namespace, asked.namespace orelse "") and sameOrAny(of.local_name, asked.name.bytes),
        else => false,
    };
}

/// Whether `asked` is the text that `kept` was made of: "*" is any.
fn sameOrAny(kept: ?[]const u8, asked: []const u8) bool {
    return std.mem.eql(u8, kept orelse "*", asked);
}

/// Whether `node`'s node document is an HTML document.
fn inHtmlDocument(node: *const NodeBase) bool {
    const document = live_collections.nodeDocument(node.instance()) orelse return false;
    return dom.document_internals.getDocumentType(document) == .html;
}

fn liveRoot(collection: *runtime.Instance) ?*runtime.Instance {
    return (Own.get(collection) orelse return null).root.get();
}

// ============================================================================
// Filling: which elements it has now
// ============================================================================

/// The elements that a filling takes, in tree order, and whether there was no memory for one. They go to the list a batch at a
/// time: one at a time was 60 instructions an element taken.
const Taken = struct {
    allocator: std.mem.Allocator,
    elements: *live_collections.LinkList,
    batch: [32]Link = undefined,
    waiting: usize = 0,
    /// How many it takes before it stops, and how many of those the batch has room for.
    left: usize = std.math.maxInt(usize),
    room: usize = 32,
    failed: bool = false,
    /// A Debug build's comparison (`checkFound`), which is no filling to a test's counts.
    checks: bool = false,

    /// The walk came to one more element, for a test's counts.
    inline fn came(self: *const Taken) void {
        if (comptime builtin.is_test) if (!self.checks) dom.work_counts.add(.list_elements);
    }

    /// No more than `most` elements.
    fn stopAfter(self: *Taken, most: usize) void {
        self.left = most;
        self.room = @min(self.batch.len, most);
    }

    inline fn take(self: *Taken, node: *NodeBase) bool {
        self.batch[self.waiting] = .to(node.instance());
        self.waiting += 1;
        return self.waiting < self.room or self.flush();
    }

    /// Whether it takes more.
    noinline fn flush(self: *Taken) bool {
        self.elements.append(self.allocator, self.batch[0..self.waiting]) catch {
            self.failed = true;
            return false;
        };
        self.stopAfter(self.left - self.waiting);
        self.waiting = 0;
        return self.left != 0;
    }

    /// `take` for a walk that hands out each element's object.
    fn add(self: *Taken, element: *runtime.Instance) error{OutOfMemory}!void {
        if (!self.take(dom.node_base.ofState(element.state))) return error.OutOfMemory;
    }

    /// Whether the list has all that was taken.
    fn end(self: *Taken) bool {
        if (!self.failed) _ = self.flush();
        return !self.failed;
    }

    /// Whether the walk came to its end, and was not stopped.
    fn isAll(self: *const Taken) bool {
        return self.left != 0;
    }
};

/// Give `found` those that `what` has below `node`, its root: the ones after `from`, the last one that it has, or all of them where that is
/// `node`, but no more than it takes to have one at `index`. False: there was no memory for one, and what it has is no answer to keep.
fn fill(what: *const What, found: *live_collections.Found, allocator: std.mem.Allocator, node: *NodeBase, from: *NodeBase, index: u32) bool {
    found.complete = true;
    // Most elements that are asked for a list have nothing below them, or a text.
    switch (what.*) {
        .nothing, .children => return true,
        .controls => {},
        else => if (node.firstChild() == null) return true,
    }
    var taken: Taken = .{ .allocator = allocator, .elements = &found.elements };
    // Twice as many as it has: who asks for one after another goes on walking a few times, and not once an element.
    if (what.isWalked()) taken.stopAfter(@max(@as(usize, index) + 1 - found.elements.len, found.elements.len));
    const filled = fillInto(&taken, what, node, from);
    found.complete = taken.isAll();
    return filled;
}

fn fillInto(taken: *Taken, what: *const What, node: *NodeBase, from: *NodeBase) bool {
    switch (what.*) {
        .nothing, .children => {},
        .every => dom.descendant_elements.forEachAfter(from, node, &struct {
            taken: *Taken,

            pub inline fn visit(self: *const @This(), one: *NodeBase) bool {
                self.taken.came();
                return self.taken.take(one);
            }
        }{ .taken = taken }),
        .qualified_name, .html_qualified_name => |*name| {
            var room: KeptName.Room = undefined;
            takeNamed(taken, node, from, ByQualifiedName{ .name = name.bytes(&room), .html = what.* == .html_qualified_name });
        },
        .in_namespace => |of| takeNamed(taken, node, from, of.*),
        .class_names => |*names| {
            var room: KeptName.Room = undefined;
            takeClasses(taken, node, from, names.bytes(&room));
        },
        .document => |filter| takeOfDocument(taken, node, from, filter),
        .named => |of| dom.tree_ordered_map.collectNamed(node.instance(), of.kind, of.name, taken, Taken.add) catch return false,
        .controls => |of| {
            const ids = takeControls(taken, node.instance(), of == .of_fieldset, false);
            if (live_collections.nodeDocument(node.instance())) |document| _ = live_collections.watchForms(document, node, ids);
        },
        .options => |which| takeOptions(taken, node.instance(), which == .selected) catch return false,
        .table => |filter| takeOfTable(taken, node, filter),
    }
    return taken.end();
}

/// HTML 4.9: the rows and the cells of a table's elements, and its bodies.
fn takeOfTable(taken: *Taken, node: *NodeBase, filter: live_collections.TableFilter) void {
    var each = @import("html").tables.Elements.of(node, filter) orelse return;
    while (each.next()) |element| if (!taken.take(element)) return;
}

/// The elements below `node`, after `from`, whose name `filter` matches (dom.descendant_elements): each name is compared once, at the first
/// element with it.
fn takeNamed(taken: *Taken, node: *NodeBase, from: *NodeBase, filter: anytype) void {
    const Names = struct {
        reader: dom.element_data.NodeReader,
        judged: dom.descendant_elements.Judged(@TypeOf(filter)),
        taken: *Taken,

        pub inline fn visit(self: *@This(), one: *NodeBase) bool {
            self.taken.came();
            return if (self.judged.passes(self.reader.viewOf(one).name)) self.taken.take(one) else true;
        }
    };
    var names: Names = .{
        // No Element installed its data: there is no element.
        .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(node.instance())) orelse return,
        .judged = .{ .filter = &filter },
        .taken = taken,
    };
    dom.descendant_elements.forEachAfter(from, node, &names);
    if (!taken.checks) noteNames(node, &names.judged);
}

/// Debug: how many names were compared for the list (tree_ordered_map.QueryStats).
inline fn noteNames(node: *NodeBase, judged: anytype) void {
    if (debug_checks) if (live_collections.nodeDocument(node.instance())) |document| dom.tree_ordered_map.noteListNames(document, judged);
}

/// DOM 4.2.6 "... whose qualified name is qualifiedName", of a collection that was made in an HTML document (`What.html_qualified_name`)
/// or in another.
const ByQualifiedName = struct {
    name: []const u8,
    html: bool,

    pub fn matches(self: *const ByQualifiedName, name: *const dom.element_name.ElementName) bool {
        return if (self.html and name.isHtml()) isLowercaseOf(name.qualified_name, self.name) else std.mem.eql(u8, name.qualified_name, self.name);
    }
};

/// Whether `text` is `name` in ASCII lowercase.
fn isLowercaseOf(text: []const u8, name: []const u8) bool {
    if (text.len != name.len) return false;
    for (text, name) |byte, of| if (byte != std.ascii.toLower(of)) return false;
    return true;
}

/// DOM 4.2.6 "the list of elements with class names", step 3: "an HTMLCollection rooted at root, whose filter matches descendant elements
/// that have all their classes in classes. The comparisons for the classes must be done in an ASCII case-insensitive manner if root's node
/// document's mode is "quirks"; otherwise in an identical to manner."
///
/// The walk reads each element's classes in place, as the class selector does: the wanted classes are numbers of the Browser's attribute
/// values, read once, and each element's class value's token list - split once for a value - is compared by number
/// (dom.element_data.ClassSet; lane nd2 batch 3).
fn takeClasses(taken: *Taken, node: *NodeBase, from: *NodeBase, names: []const u8) void {
    const scope = runtime.BrowserScope.ofInstance(node.instance());
    const document = live_collections.nodeDocument(node.instance());
    const quirks = if (document) |one| dom.document_internals.getMode(one) == .quirks else false;
    const Classes = struct {
        reader: dom.element_data.NodeReader,
        wanted: dom.element_data.ClassSet,
        taken: *Taken,

        pub inline fn visit(self: *@This(), one: *NodeBase) bool {
            self.taken.came();
            // Most elements have no class, and are asked nothing more.
            if (self.reader.classIdOf(one) == .empty) return true;
            return if (self.wanted.matches(self.reader.viewOf(one))) self.taken.take(one) else true;
        }
    };
    var classes: Classes = .{
        .reader = dom.element_data.NodeReader.of(scope) orelse return,
        .wanted = .init(scope, names, quirks),
        .taken = taken,
    };
    dom.descendant_elements.forEachAfter(from, node, &classes);
}

/// HTML 3.1.5: a document's own collections.
fn takeOfDocument(taken: *Taken, node: *NodeBase, from: *NodeBase, filter: live_collections.DocumentFilter) void {
    const Listed = struct {
        reader: dom.element_data.NodeReader,
        judged: dom.descendant_elements.Judged(DocumentNames),
        filter: live_collections.DocumentFilter,
        taken: *Taken,

        pub inline fn visit(self: *@This(), one: *NodeBase) bool {
            self.taken.came();
            const data = self.reader.viewOf(one);
            if (!self.judged.passes(data.name)) return true;
            // HTML's link and anchor filters ask for PRESENCE, including an empty
            // value, and only a null-namespace href/name attribute counts.
            const wanted = switch (self.filter) {
                .links => dom.element_data.hasAttribute(data, "href"),
                .anchors => dom.element_data.hasAttribute(data, "name"),
                else => true,
            };
            return if (wanted) self.taken.take(one) else true;
        }
    };
    var listed: Listed = .{
        .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(node.instance())) orelse return,
        .judged = .{ .filter = &.{ .filter = filter } },
        .filter = filter,
        .taken = taken,
    };
    dom.descendant_elements.forEachAfter(from, node, &listed);
    if (!taken.checks) noteNames(node, &listed.judged);
}

/// The names a document's own collection (HTML 3.1.5) can take.
const DocumentNames = struct {
    filter: live_collections.DocumentFilter,

    pub fn matches(self: *const DocumentNames, name: *const dom.element_name.ElementName) bool {
        return switch (self.filter) {
            .images => name.is(.html, "img"),
            .embeds => name.is(.html, "embed"),
            .forms => name.is(.html, "form"),
            .scripts => name.is(.html, "script"),
            .links => name.is(.html, "a") or name.is(.html, "area"),
            .anchors => name.is(.html, "a"),
        };
    }
};

/// HTML 4.10.7: a select's options, or the selected ones of them.
fn takeOptions(taken: *Taken, select: *runtime.Instance, selected_only: bool) !void {
    const multiple = try interfaces.HTMLSelectElement.get_multiple(select);
    const Visitor = struct {
        taken: *Taken,
        selected_only: bool,
        multiple: bool,
        /// Which one a select of one has: resolved once, not once for each option.
        selected_index: i32,
        index: usize = 0,

        fn visit(self: *@This(), option: *runtime.Instance) anyerror!void {
            const index = self.index;
            self.index += 1;
            if (self.selected_only) {
                if (self.multiple) {
                    if (!(try interfaces.HTMLOptionElement.get_selected(option))) return;
                } else if (self.selected_index < 0 or index != @as(usize, @intCast(self.selected_index))) return;
            }
            try self.taken.add(option);
        }
    };
    var visitor: Visitor = .{
        .taken = taken,
        .selected_only = selected_only,
        .multiple = multiple,
        .selected_index = if (selected_only and !multiple) try interfaces.HTMLSelectElement.get_selectedIndex(select) else -1,
    };
    try @import("html").forms.options.forEach(select, &visitor, Visitor.visit);
}

/// Take the controls of `owner`, a form, or a fieldset if it is said so: a form's listed elements, but for image buttons
/// "for historical reasons" (HTML 4.10.3 `elements`), and the listed elements below a fieldset, whoever owns them (4.10.15). The
/// IDs they name their forms by (html.forms.held_elements). `asking`: a Debug build's comparison, each element asked.
fn takeControls(taken: *Taken, owner: *runtime.Instance, of_fieldset: bool, asking: bool) u32 {
    const forms = @import("html").form_associated;
    if (of_fieldset) {
        var listed: BelowFieldset = .{ .taken = taken, .reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(owner)) orelse return 0 };
        dom.descendant_elements.forEach(dom.node_base.ofState(owner.state), &listed);
        // Whoever owns them: a control's form is not asked for.
        return 0;
    }
    var held = if (asking) forms.heldByAsking(owner) else forms.heldBy(owner);
    while (held.next()) |element| {
        if (element.stateAs(interfaces.HTMLImageElement.State) != null or forms.isImageButton(element)) continue;
        if (!taken.take(dom.node_base.ofState(element.state))) break;
    }
    return held.ids;
}

/// The walk that finds the listed elements below a fieldset. Of most elements it reads a word, the address of their name.
const BelowFieldset = struct {
    reader: dom.element_data.NodeReader,
    taken: *Taken,

    pub inline fn visit(self: *@This(), node: *NodeBase) bool {
        return if (dom.form_watch.nameMatters(self.reader.viewOf(node).name)) self.take(node) else true;
    }

    noinline fn take(self: *@This(), node: *NodeBase) bool {
        return if (@import("html").form_associated.isListed(node.instance())) self.taken.take(node) else true;
    }
};

// ============================================================================
// Whether what it has is what it is of still
// ============================================================================

/// Whether `found` is what `what` is of `node`, its root, now: until a change that can touch it, by a number of the document's that moves with
/// a change of what it depends on. Of a form's controls that is their ancestors, the form attribute and the IDs it names, input types, a
/// parser association, a form-associated custom element's upgrade (dom.form_watch); of most others which elements there are, and one
/// attribute of theirs (`Stands`). A select's selected options are asked for at each read, and never stand.
inline fn isUnchanged(found: *live_collections.Found, what: *const What, node: *NodeBase) bool {
    const same = found.stands(node);
    if (comptime debug_checks) if (same) checkFound(found, what, node);
    return same;
}

/// What a collection has now, in tree order. A node's `children` are read off its links, by the count and the place among them that a long
/// list keeps in the node (dom.child_index); every other collection keeps an array of what it found.
const Elements = union(enum) {
    found: []const Link,
    children: *NodeBase,

    /// Of a link whose element is gone: a change that its document did not tell of.
    const Gone = error{Gone};

    inline fn len(self: Elements) u32 {
        return switch (self) {
            .found => |links| @intCast(links.len),
            .children => |parent| dom.child_index.elements.lengthHere(parent),
        };
    }

    /// The element at `index`, or null past the last one.
    inline fn at(self: Elements, index: u32) Gone!?*NodeBase {
        return switch (self) {
            .found => |links| if (index < links.len) dom.node_base.ofState((links[index].get() orelse return error.Gone).state) else null,
            .children => |parent| dom.child_index.elements.itemHere(parent, index),
        };
    }

    /// One after another.
    fn iterate(self: Elements) Iterator {
        return switch (self) {
            .found => |links| .{ .found = links },
            .children => |parent| .{ .child = parent.firstElementChild() },
        };
    }

    const Iterator = struct {
        found: []const Link = &.{},
        child: ?*NodeBase = null,

        inline fn next(self: *Iterator) Gone!?*NodeBase {
            if (self.child) |one| {
                self.child = one.nextElementSibling();
                return one;
            }
            if (self.found.len == 0) return null;
            const link = self.found[0];
            self.found = self.found[1..];
            return dom.node_base.ofState((link.get() orelse return error.Gone).state);
        }
    };
};

/// The elements the collection has now, all of them: filled again where the tree has changed since it was. Filling reaches nothing of V8's,
/// but a number for what the collection keeps (engine.instanceStorageChanged), so a direct member does it.
inline fn elementsNow(internal: *InternalState) Elements {
    return elementsTo(internal, std.math.maxInt(u32));
}

/// `elementsNow` for who asks for the element at `index` alone: the first ones, that one among them, or all where there is none. What most
/// pages ask a list by a name for is its first element, `document.getElementsByTagName('script')[0]`, which a walk has found when it comes
/// to it. (So does Gecko's nsContentList::PopulateSelf. Blink's CollectionIndexCache::NodeAt stops there for `item(0)`, but `list[0]` asks
/// for the length first: 187,000 instructions of Chrome 160's after an element came to a page of 2,200.)
inline fn elementsTo(internal: *InternalState, index: u32) Elements {
    const found = &internal.found;
    if (internal.what != .nothing) {
        const node = internal.root.treeNode() orelse return .{ .found = &.{} };
        if (internal.what == .children) return .{ .children = node };
        if (!isUnchanged(found, &internal.what, node)) fillAgain(internal, node, index) else if (!found.complete and index >= found.elements.len) fillOn(internal, node, index);
    }
    return .{ .found = found.elements.slice() };
}

noinline fn fillAgain(internal: *InternalState, node: *NodeBase, index: u32) void {
    dom.work_counts.add(.lists_filled);
    const found = &internal.found;
    found.clear();
    // First, so that what changes the document while it is filled is seen by the next read.
    const lasts = switch (internal.what) {
        .nothing, .children => true,
        .options => |which| which == .all and Stands.begin(found, &internal.what, node),
        else => Stands.begin(found, &internal.what, node),
    };
    // What is not all of them is no answer to keep.
    if (!fillFrom(internal, node, node, index) or !lasts) found.endStanding();
}

/// The elements behind the last one that it has, up to the one at `index`. Nothing changed since that was found.
noinline fn fillOn(internal: *InternalState, node: *NodeBase, index: u32) void {
    const has = internal.found.elements.slice();
    const last = has[has.len - 1].get() orelse invariant.fail(@src(), "an element of a list that stands is gone");
    if (!fillFrom(internal, node, dom.node_base.ofState(last.state), index)) internal.found.endStanding();
}

fn fillFrom(internal: *InternalState, node: *NodeBase, from: *NodeBase, index: u32) bool {
    const kept = internal.found.outsideBytes();
    // The array that the elements are in may grow (it stays from one filling to the next): the engine counts what this collection's
    // wrapper keeps alive again (GitHub #321).
    defer if (internal.found.outsideBytes() != kept) engine.instanceStorageChanged(internal.collection);
    return fill(&internal.what, &internal.found, runtime.allocatorOf(internal.collection), node, from, index);
}

/// Debug: a list that says it is unchanged is what a walk finds now, asked again whenever the page changed since (HTMLFormElement's
/// `checkNamed`). One that stands by the tree version did not.
fn checkFound(found: *live_collections.Found, what: *const What, node: *NodeBase) void {
    if (what.* == .named) return;
    const document = live_collections.nodeDocument(node.instance()) orelse return;
    const version = live_collections.treeVersion(document) orelse return;
    if (found.checked_at == version or !dom.refcount.comparesForms(document)) return;
    found.checked_at = version;
    const allocator = runtime.allocatorOf(node.instance());
    var elements: live_collections.LinkList = .{};
    defer elements.deinit(allocator);
    var taken: Taken = .{ .allocator = allocator, .elements = &elements, .checks = true };
    if (what.* == .controls) {
        _ = takeControls(&taken, node.instance(), what.controls == .of_fieldset, true);
        if (!taken.end()) return;
    } else if (!fillInto(&taken, what, node, node)) return;
    const now = elements.slice();
    const kept = found.elements.slice();
    invariant.assert(if (found.complete) now.len == kept.len else now.len >= kept.len, @src());
    for (now[0..kept.len], kept) |a, b| invariant.assert(a.instance == b.instance, @src());
}

// ============================================================================
// What script reads
// ============================================================================

/// `length`: "the number of nodes represented by the collection" (DOM 4.2.10.2).
pub fn get_length(collection: *runtime.Instance) anyerror!u32 {
    return elementsNow(Own.get(collection) orelse return 0).len();
}

/// `item(index)`: "the indexth element in the collection", or null.
pub fn call_item(collection: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
    const element = elementsTo(Own.get(collection) orelse return null, index).at(index) catch return null;
    return (element orelse return null).instance();
}

/// `namedItem(key)`: "the first element in the collection for which at least one of the following is true: it has an ID which is key; it is
/// in the HTML namespace and has a name attribute whose value is key; or null if there is no such element", and none for the empty string.
pub fn call_namedItem(collection: *runtime.Instance, name: runtime.DOMString) anyerror!?*runtime.Instance {
    return firstNamed(elementsNow(Own.get(collection) orelse return null), name.asSlice());
}

fn firstNamed(elements: Elements, key: []const u8) ?*runtime.Instance {
    if (key.len == 0) return null;
    var each = elements.iterate();
    while (each.next() catch return null) |element| {
        const names = namesOf(element.instance()) orelse continue;
        if (names.has(key)) return element.instance();
    }
    return null;
}

/// Whether `name` is one of the collection's supported property names
/// (WebIDL 3.9.7 step 1 for one name): its non-empty ids and names, which
/// are exactly the strings namedItem finds an element for - read through
/// the same attribute reads as `getSupportedPropertyNames`, so the two
/// answers cannot differ. WebKit's HTMLCollection::isSupportedPropertyName
/// asks its named-element cache the same way; the list is built only for
/// enumeration.
pub fn isSupportedPropertyName(collection: *runtime.Instance, name: runtime.DOMString) anyerror!bool {
    return (try call_namedItem(collection, name)) != null;
}

/// DOM 4.2.10.2 "the supported property names": each element's ID and then, of an element in the HTML namespace, its name, in tree order,
/// "ignoring later duplicates", and no empty ones.
pub fn getSupportedPropertyNames(collection: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
    return namesIn(elementsNow(Own.get(collection) orelse return &.{}), allocator);
}

fn namesIn(elements: Elements, allocator: std.mem.Allocator) ![]runtime.DOMString {
    var names: std.ArrayListUnmanaged(runtime.DOMString) = .empty;
    errdefer {
        for (names.items) |*n| n.deinit(allocator);
        names.deinit(allocator);
    }
    var each = elements.iterate();
    while (each.next() catch null) |element| {
        const element_names = namesOf(element.instance()) orelse continue;
        try appendUniqueName(&names, allocator, element_names.id);
        if (element_names.name) |value| try appendUniqueName(&names, allocator, value);
    }
    return names.toOwnedSlice(allocator);
}

/// `children` as the page has it: a list with no instance (codegen held_results.zig, "Kept objects"), each of whose members is a function
/// of the node it is of. What lasts is the node's own - the number of its elements and a place among them (dom.child_index), and where
/// the names were found that script asked for (`childNames`) - so a list that has an instance, an isolated world's, asks here too.
pub const kept_children = struct {
    pub fn kept_get_length(node: *runtime.Instance) anyerror!u32 {
        return kept_direct_length(dom.node_base.ofState(node.state));
    }

    pub fn kept_call_item(node: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
        return (itemHere(dom.node_base.ofState(node.state), index) orelse return null).registeredInstance();
    }

    pub fn kept_call_namedItem(node: *runtime.Instance, name: runtime.DOMString) anyerror!?*runtime.Instance {
        return firstNamed(.{ .children = dom.node_base.ofState(node.state) }, name.asSlice());
    }

    pub fn kept_isSupportedPropertyName(node: *runtime.Instance, name: runtime.DOMString) anyerror!bool {
        return (try kept_call_namedItem(node, name)) != null;
    }

    pub fn kept_getSupportedPropertyNames(node: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
        return namesIn(.{ .children = dom.node_base.ofState(node.state) }, allocator);
    }

    pub inline fn kept_direct_length(node: *const NodeBase) u32 {
        return dom.child_index.elements.lengthHere(@constCast(node));
    }

    pub inline fn kept_direct_item(node: *const NodeBase, index: u32) error{AskGeneric}!?*const NodeBase {
        dom.work_counts.add(.list_items);
        return itemHere(node, index);
    }

    inline fn itemHere(node: *const NodeBase, index: u32) ?*NodeBase {
        return dom.child_index.elements.itemHere(@constCast(node), index);
    }

    pub fn kept_direct_item_run(node: *const NodeBase, from: u32, nodes: []*const NodeBase) u32 {
        return dom.child_index.elements.run(@constCast(node), from, nodes);
    }

    pub fn kept_direct_item_place(node: *const NodeBase, child: *const NodeBase, from: u32) error{AskGeneric}!?u32 {
        if (child.parent_node != node or child.node_type != NodeBase.ELEMENT_NODE) return null;
        const place = dom.child_index.elements.indexOf(@constCast(node), @constCast(child));
        return if (place < from) null else place;
    }

    pub inline fn kept_direct_namedItem(node: *const NodeBase, name: *dom.CallText) error{AskGeneric}!?*const NodeBase {
        const parent = @constCast(node);
        const place = known: {
            if (parent.child_facts.names_known) if (childNames(parent)) |answers| if (answers.has(name)) break :known name_answers.NameAnswers.placeOf(name);
            break :known try findChild(parent, name);
        };
        if (comptime debug_checks) checkPlace(.{ .children = parent }, false, name, place);
        return if (place == name_answers.nobody) null else itemHere(parent, place);
    }
};

/// `rows` of a table and of a section of one, and a row's `cells`, as the page has them.
pub const kept_rows = KeptOfTable(.found_list, rowsOf);
/// A table's `tBodies`.
pub const kept_bodies = KeptOfTable(.found_more, bodiesOf);

fn rowsOf(element: *const NodeBase) live_collections.TableFilter {
    const instance = element.instance();
    if (instance.stateAs(interfaces.HTMLTableRowElement.State) != null) return .row_cells;
    return if (instance.stateAs(interfaces.HTMLTableElement.State) != null) .table_rows else .section_rows;
}

fn bodiesOf(_: *const NodeBase) live_collections.TableFilter {
    return .bodies;
}

/// A list of a table's elements with no instance (codegen held_results.zig, "Kept objects"), each of whose members is a function of the element
/// it is of. What it found is in the element's rare data, `field`, from the first read that has a child to look at on: a page asks most
/// of the tables that it makes for their rows before there is one.
fn KeptOfTable(comptime field: dom.node_rare_data.Field, comptime filterOf: fn (*const NodeBase) live_collections.TableFilter) type {
    return struct {
        pub fn kept_get_length(node: *runtime.Instance) anyerror!u32 {
            return kept_direct_length(dom.node_base.ofState(node.state));
        }

        pub fn kept_call_item(node: *runtime.Instance, index: u32) anyerror!?*runtime.Instance {
            const element = elementsOf(dom.node_base.ofState(node.state)).at(index) catch return null;
            return (element orelse return null).registeredInstance();
        }

        pub fn kept_call_namedItem(node: *runtime.Instance, name: runtime.DOMString) anyerror!?*runtime.Instance {
            return firstNamed(elementsOf(dom.node_base.ofState(node.state)), name.asSlice());
        }

        pub fn kept_isSupportedPropertyName(node: *runtime.Instance, name: runtime.DOMString) anyerror!bool {
            return (try kept_call_namedItem(node, name)) != null;
        }

        pub fn kept_getSupportedPropertyNames(node: *runtime.Instance, allocator: std.mem.Allocator) ![]runtime.DOMString {
            return namesIn(elementsOf(dom.node_base.ofState(node.state)), allocator);
        }

        pub inline fn kept_direct_length(node: *const NodeBase) u32 {
            return elementsOf(node).len();
        }

        pub inline fn kept_direct_item(node: *const NodeBase, index: u32) error{AskGeneric}!?*const NodeBase {
            dom.work_counts.add(.list_items);
            return elementsOf(node).at(index) catch error.AskGeneric;
        }

        pub fn kept_direct_item_run(node: *const NodeBase, from: u32, nodes: []*const NodeBase) u32 {
            return live_collections.runOf(elementsOf(node).found, from, nodes);
        }

        pub fn kept_direct_item_place(node: *const NodeBase, child: *const NodeBase, from: u32) error{AskGeneric}!?u32 {
            return live_collections.placeOf(elementsOf(node).found, child, from);
        }

        pub inline fn kept_direct_namedItem(node: *const NodeBase, name: *dom.CallText) error{AskGeneric}!?*const NodeBase {
            const elements = elementsOf(node);
            if (elements.found.len == 0) return null;
            // Where there are elements they were found, and stand.
            const found = dom.node_rare_data.get(node.rare, field).?;
            const place = if (found.answers.has(name)) name_answers.NameAnswers.placeOf(name) else try findName(node, elements, found, name);
            if (comptime debug_checks) checkPlace(elements, false, name, place);
            return if (place == name_answers.nobody) null else elements.at(place) catch error.AskGeneric;
        }

        noinline fn findName(node: *const NodeBase, elements: Elements, found: *live_collections.Found, name: *dom.CallText) error{AskGeneric}!name_answers.Place {
            if (!Stands.withNames(found, &.{ .table = filterOf(node) }, node)) return error.AskGeneric;
            const look: Look = .{ .elements = elements, .answers = &found.answers, .several = false, .allocator = runtime.allocatorOf(node.instance()) };
            return look.find(name, true);
        }

        /// The elements that the list of `node` has now.
        inline fn elementsOf(node: *const NodeBase) Elements {
            if (node.firstChild() == null) return .{ .found = &.{} };
            if (dom.node_rare_data.get(node.rare, field)) |found| if (found.stands(node)) {
                if (comptime debug_checks) checkFound(found, &.{ .table = filterOf(node) }, @constCast(node));
                return .{ .found = found.elements.slice() };
            };
            return .{ .found = lookAgain(@constCast(node)) };
        }

        noinline fn lookAgain(node: *NodeBase) []const Link {
            dom.work_counts.add(.lists_filled);
            const context = node.rareContext();
            // With no memory for what it finds a list has nothing to say.
            const found = dom.node_rare_data.ensureOwn(context, &node.rare, field) catch return &.{};
            found.clear();
            const what: What = .{ .table = filterOf(node) };
            const lasts = Stands.begin(found, &what, node);
            const kept = found.outsideBytes();
            const filled = fill(&what, found, context.allocator, node, node, std.math.maxInt(u32));
            if (context.memory) |memory| memory.add(found.outsideBytes() - kept);
            if (!filled or !lasts) found.endStanding();
            return found.elements.slice();
        }
    };
}

fn appendUniqueName(names: *std.ArrayListUnmanaged(runtime.DOMString), allocator: std.mem.Allocator, value: []const u8) !void {
    if (value.len == 0) return;
    for (names.items) |existing| {
        if (std.mem.eql(u8, existing.asSlice(), value)) return;
    }
    var cloned = try runtime.DOMString.initDupe(allocator, value);
    errdefer cloned.deinit(allocator);
    try names.append(allocator, cloned);
}

/// The two strings an element of the collection is named by, read in place:
/// its ID (Element.id) and its `name` attribute, in no namespace as the ID
/// is. namedItem and the supported property names read both here, so
/// they cannot disagree, and neither copies a string per element (a named
/// read of form.elements made four copies per control).
const ElementNames = struct {
    id: []const u8,
    name: ?[]const u8,

    /// Whether it is named `name`, which is not empty.
    fn has(self: ElementNames, name: []const u8) bool {
        return std.mem.eql(u8, self.id, name) or if (self.name) |own| std.mem.eql(u8, own, name) else false;
    }
};

fn namesOf(element: *runtime.Instance) ?ElementNames {
    const data = dom.element_data.of(element) orelse return null;
    // DOM 4.2.10.2: an element names the collection by its `name` attribute
    // only when it "is in the HTML namespace" - namedItem's second case and
    // the supported property names' alike. Any element's name counted, so a
    // non-HTML element's was found by name, listed by
    // Object.getOwnPropertyNames and `in` (dom/nodes/Element-children.html,
    // Element- and Document-getElementsByTagName.html,
    // dom/collections/HTMLCollection-supported-property-names.html; Chrome
    // 157, Firefox 160 and Safari 27.2 pass). The name attribute is the one in
    // no namespace, as every attribute HTML and DOM name is and as the three
    // read it (Blink Element::GetNameAttribute, WebKit getNameAttribute, Gecko
    // nsGkAtoms::name in kNameSpaceID_None): `setAttributeNS('urn:x', 'name',
    // 'a')` names nothing.
    const name: ?[]const u8 = if (data.name.isHtml()) data.findValue(null, "name") else null;
    return .{ .id = data.idValue(), .name = name };
}

// ----------------------------------------------------------------------------
// Direct members (src/webidl/codegen/direct_members.zig; lane bind621, GitHub
// #621). Each answers for every collection, and fills the one that has to be.
// `inline`: "an item, no item, or ask the generic callback" is three answers,
// which a function returns through memory, and the caller read it back wider
// than it was written: one stalled load a call.
// ----------------------------------------------------------------------------

inline fn internalOf(state: *const State) error{AskGeneric}!*InternalState {
    return @constCast(Own.ofState(state) orelse return error.AskGeneric);
}

pub inline fn direct_length(collection: dom.WithState(State)) u32 {
    return elementsNow(internalOf(collection.state) catch return 0).len();
}

pub inline fn direct_item(state: *const State, index: u32) error{AskGeneric}!?*const NodeBase {
    dom.work_counts.add(.list_items);
    return elementsTo(try internalOf(state), index).at(index) catch error.AskGeneric;
}

/// NodeList.direct_item_run's of a collection.
pub fn direct_item_run(state: *const State, from: u32, nodes: []*const NodeBase) u32 {
    return switch (elementsNow(internalOf(state) catch return 0)) {
        .found => |links| live_collections.runOf(links, from, nodes),
        .children => |parent| kept_children.kept_direct_item_run(parent, from, nodes),
    };
}

/// NodeList.direct_item_place's.
pub fn direct_item_place(state: *const State, node: *const NodeBase, from: u32) error{AskGeneric}!?u32 {
    switch (elementsNow(try internalOf(state))) {
        .found => |links| return live_collections.placeOf(links, node, from),
        .children => |parent| return kept_children.kept_direct_item_place(parent, node, from),
    }
}

/// `namedItem(name)`, and `collection[name]`. Of the controls of a form more than one may have the name, and then
/// HTMLFormControlsCollection's answer is a list of them and HTMLCollection's the first: the generic callback's.
pub inline fn direct_namedItem(state: *const State, name: *dom.CallText) error{AskGeneric}!?*const NodeBase {
    const internal = try internalOf(state);
    const elements = elementsNow(internal);
    if (elements == .children) return kept_children.kept_direct_namedItem(elements.children, name);
    const place = if (internal.found.answers.has(name)) name_answers.NameAnswers.placeOf(name) else try findPlace(internal, elements, name);
    if (comptime debug_checks) checkPlace(elements, namesAreLists(internal), name, place);
    if (place == name_answers.several) return error.AskGeneric;
    if (place == name_answers.nobody) return null;
    return elements.at(place) catch error.AskGeneric;
}

/// Where `name` is among the elements, looked for and kept. The answers stand as long as the elements do, which `elementsNow` asked: from
/// the first name on until a change of an ID or a name too.
noinline fn findPlace(internal: *InternalState, elements: Elements, name: *dom.CallText) error{AskGeneric}!name_answers.Place {
    if (!Stands.withNames(&internal.found, &internal.what, internal.root.treeNode() orelse return error.AskGeneric)) return error.AskGeneric;
    const look: Look = .{
        .elements = elements,
        .answers = &internal.found.answers,
        .several = namesAreLists(internal),
        .allocator = runtime.allocatorOf(internal.collection),
    };
    return look.find(name, true);
}

/// Where the names were found that script asked `parent`'s `children` for, whichever object it has of them; none before a second name is
/// asked for in one state. They stand while the children are the same, and none of them has another ID or name (NodeBase.ChildFacts.
/// names_known).
inline fn childNames(parent: *const NodeBase) ?*name_answers.NameAnswers {
    return dom.node_rare_data.get(parent.rare, .child_names);
}

/// `findPlace` among the elements that are children of `parent`.
noinline fn findChild(parent: *NodeBase, name: *dom.CallText) error{AskGeneric}!name_answers.Place {
    const known = parent.child_facts.names_known;
    // The first look in a state keeps nothing: a page asks each of its rows for one name.
    const answers = childNames(parent) orelse if (known) dom.node_rare_data.ensureOwn(parent.rareContext(), &parent.rare, .child_names) catch null else null;
    parent.child_facts.names_known = true;
    const look: Look = .{ .elements = .{ .children = parent }, .answers = answers, .several = false, .allocator = runtime.allocatorOf(parent.instance()) };
    return look.find(name, known);
}

/// A look for a name among a list's elements.
const Look = struct {
    elements: Elements,
    /// Where the names asked for before were found; none for a look that keeps nothing.
    answers: ?*name_answers.NameAnswers,
    /// More than one element of a name is an answer of its own (`namesAreLists`).
    several: bool,
    allocator: std.mem.Allocator,

    /// `known`: what `answers` has stands.
    fn find(self: *const Look, name: *dom.CallText, known: bool) error{AskGeneric}!name_answers.Place {
        if (name.len == 0) return name_answers.nobody;
        const first = ((self.elements.at(0) catch return error.AskGeneric) orelse return name_answers.nobody).instance();
        const scope = runtime.BrowserScope.ofInstance(first);
        // The name as an attribute value's number: with none, no attribute of the Browser has the value.
        const values = dom.attribute_values.tableOf(scope) orelse return name_answers.nobody;
        const wanted = values.recallText(name);
        const answers = self.answers orelse return if (wanted == .empty) name_answers.nobody else self.placeOf(scope, wanted);
        if (known) {
            if (answers.again(wanted)) |place| {
                answers.tell(name, place);
                return place;
            }
        } else answers.end();
        const stamps = dom.agent_hosts.stampsOf(first.ctx);
        answers.begin(stamps);
        const place = if (wanted == .empty) name_answers.nobody else try self.placeOf(scope, wanted);
        answers.keep(stamps, name, wanted, place);
        return place;
    }

    /// Where the element named `wanted` is: the first of them, or `several` when more than one of a form's controls is.
    fn placeOf(self: *const Look, scope: *runtime.BrowserScope, wanted: dom.attribute_values.ValueId) error{AskGeneric}!name_answers.Place {
        const reader = dom.element_data.NodeReader.of(scope) orelse return error.AskGeneric;
        if (self.answers) |answers| {
            var makes_table = false;
            if (answers.tableNow(self.elements.len(), &makes_table)) |table| return table.places.get(wanted) orelse name_answers.nobody;
            if (makes_table) if (try self.tableOfNames(answers, reader)) |table| return table.places.get(wanted) orelse name_answers.nobody;
        }
        var found = name_answers.nobody;
        var place: name_answers.Place = 0;
        var each = self.elements.iterate();
        while (each.next() catch return error.AskGeneric) |element| : (place += 1) {
            if (!isNamed(reader.viewOf(element), wanted)) continue;
            if (!self.several) return place;
            if (found != name_answers.nobody) return name_answers.several;
            found = place;
        }
        return found;
    }

    /// Every name of the list. Null when there is no memory: the list is walked.
    noinline fn tableOfNames(self: *const Look, answers: *name_answers.NameAnswers, reader: dom.element_data.NodeReader) error{AskGeneric}!?*name_answers.NameAnswers.Table {
        const table = answers.newTable(self.allocator) catch return null;
        var place: name_answers.Place = 0;
        var each = self.elements.iterate();
        while (each.next() catch return error.AskGeneric) |element| : (place += 1) {
            const data = reader.viewOf(element);
            for (data.data.stored()) |entry| {
                if (entry.name != id_attribute and !(entry.name == name_attribute and data.name.isHtml())) continue;
                table.add(self.allocator, entry.value, place, self.several) catch return null;
            }
        }
        table.stamp = answers.stamp;
        return table;
    }
};

/// Whether a name more than one element has is another answer than the first of them: of `form.elements`
/// (HTMLFormControlsCollection.namedItem).
inline fn namesAreLists(internal: *const InternalState) bool {
    return internal.what == .controls and internal.what.controls == .of_form;
}

const id_attribute = dom.attribute_names.comptimeLocalId("id");
const name_attribute = dom.attribute_names.comptimeLocalId("name");

/// DOM 4.2.10.2: "it has an ID which is key; it is in the HTML namespace and has a name attribute whose value is key" - both
/// attributes in no namespace, as Element.id and the browsers' name reads.
inline fn isNamed(data: dom.element_data.View, wanted: dom.attribute_values.ValueId) bool {
    for (data.data.stored()) |entry| {
        if (entry.value != wanted) continue;
        if (entry.name == id_attribute or (entry.name == name_attribute and data.name.isHtml())) return true;
    }
    return false;
}

/// Debug: what a direct read answers is what a walk along the list finds, by the names' own bytes; `several` as `Look` has it.
fn checkPlace(elements: Elements, several: bool, name: *const dom.CallText, place: name_answers.Place) void {
    var found = name_answers.nobody;
    var at: name_answers.Place = 0;
    var each = elements.iterate();
    while (each.next() catch return) |element| : (at += 1) {
        const names = namesOf(element.instance()) orelse continue;
        if (name.len == 0 or !names.has(name.bytes())) continue;
        found = if (found != name_answers.nobody) name_answers.several else at;
        if (found == name_answers.several or !several) break;
    }
    invariant.assert(found == place, @src());
}
