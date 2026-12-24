//! HTML 4.9: table collections and the internal table mutation algorithms.
//! HTMLTableRowsCollection in WebKit uses the same three traversal phases:
//! https://github.com/WebKit/WebKit/blob/main/Source/WebCore/html/HTMLTableRowsCollection.cpp
const std = @import("std");
const runtime = @import("runtime");
const interfaces = @import("interfaces");
const dom = @import("dom");
const Filter = dom.live_collections.TableFilter;
const NodeBase = dom.NodeBase;

/// `owner`'s [SameObject] collection of the rows, sections or cells `filter` names, for its getter: the one `kept` has, or a new one.
pub fn collection(kept: *dom.same_object_cache.KeptCollection, owner: *runtime.Instance, filter: Filter, comptime attribute: []const u8) !*runtime.Instance {
    if (try kept.get(owner, attribute)) |child| return child;
    const child = try interfaces.HTMLCollection.init(owner.ctx.allocator, owner.ctx);
    errdefer runtime.Instance.deinit(child);
    try dom.live_collections.table(child, owner, filter);
    try kept.keep(owner, child, attribute);
    return child;
}

pub fn isNamed(node: *runtime.Instance, comptime name: []const u8) bool {
    const data = dom.element_data.of(node) orelse return false;
    return data.name.is(.html, name);
}

pub fn firstChildNamed(parent: *runtime.Instance, comptime name: []const u8) !?*runtime.Instance {
    var child = try interfaces.Node.get_firstChild(parent);
    while (child) |current| : (child = try interfaces.Node.get_nextSibling(current)) {
        if (isNamed(current, name)) return current;
    }
    return null;
}

/// The elements of one of a table's lists, in its order, one after another along the links: a child of `root` each, or - of `table_rows` - a
/// child of a section that is one. They are told by their names, which decide the interface that an HTML element implements; no other
/// element's name is one. (One that is in a section of another table, or in a section's section, is none.)
///
/// Nothing is allocated, and nothing is to run between two of them that changes the table.
pub const Elements = struct {
    reader: dom.element_data.NodeReader,
    filter: Filter,
    root: *NodeBase,
    /// Which of the table's children the pass is for: `table_rows` comes past them three times. The rows in its thead elements first, then its
    /// own and those of its tbody elements, then those in its tfoot elements.
    pass: enum { heads, bodies, feet } = .heads,
    /// Where the walk is: the next one to look at, or none any more; and the section that it is in, if it is in one.
    at: ?*NodeBase,
    within: ?*NodeBase = null,

    /// Null in a process where no Element is.
    pub fn of(root: *NodeBase, filter: Filter) ?Elements {
        const reader = dom.element_data.NodeReader.of(runtime.BrowserScope.ofInstance(root.instance())) orelse return null;
        return .{ .reader = reader, .filter = filter, .root = root, .at = root.firstElementChild() };
    }

    pub fn next(self: *Elements) ?*NodeBase {
        while (true) {
            const node = self.at orelse {
                if (self.within) |section| {
                    self.at = section.nextElementSibling();
                    self.within = null;
                    continue;
                }
                if (self.filter != .table_rows) return null;
                self.pass = switch (self.pass) {
                    .heads => .bodies,
                    .bodies => .feet,
                    .feet => return null,
                };
                self.at = self.root.firstElementChild();
                continue;
            };
            self.at = node.nextElementSibling();
            const name = self.reader.viewOf(node).name;
            switch (self.filter) {
                .bodies => if (name.is(.html, "tbody")) return node,
                .section_rows => if (name.is(.html, "tr")) return node,
                .row_cells => if (name.is(.html, "td") or name.is(.html, "th")) return node,
                .table_rows => {
                    if ((self.within != null or self.pass == .bodies) and name.is(.html, "tr")) return node;
                    if (self.within == null and name.is(.html, switch (self.pass) {
                        .heads => "thead",
                        .bodies => "tbody",
                        .feet => "tfoot",
                    })) {
                        self.within = node;
                        self.at = node.firstElementChild();
                    }
                },
            }
        }
    }
};

/// Visit each of `root`'s elements that `filter` names (`Elements`).
pub fn forEach(root: *runtime.Instance, filter: Filter, context: anytype, comptime visit: fn (@TypeOf(context), *runtime.Instance) anyerror!void) anyerror!void {
    var each = Elements.of(dom.node_base.ofState(root.state), filter) orelse return;
    while (each.next()) |element| try visit(context, element.instance());
}

const Scan = struct {
    length: usize = 0,
    wanted: i32,
    at: ?*runtime.Instance = null,
    last: ?*runtime.Instance = null,

    fn visit(self: *Scan, node: *runtime.Instance) anyerror!void {
        if (self.wanted >= 0 and self.length == @as(usize, @intCast(self.wanted))) self.at = node;
        self.length += 1;
        self.last = node;
    }
};

pub fn indexOf(root: *runtime.Instance, filter: Filter, target: *runtime.Instance) !i32 {
    const Index = struct {
        target: *runtime.Instance,
        length: i32 = 0,
        found: i32 = -1,
        fn visit(self: *@This(), node: *runtime.Instance) anyerror!void {
            if (node == self.target) self.found = self.length;
            self.length += 1;
        }
    };
    var index = Index{ .target = target };
    try forEach(root, filter, &index, Index.visit);
    return index.found;
}

/// HTML section.insertRow and row.insertCell, steps 1–6.
pub fn insertChild(root: *runtime.Instance, filter: Filter, comptime name: []const u8, index: i32) !*runtime.Instance {
    var scan = Scan{ .wanted = index };
    try forEach(root, filter, &scan, Scan.visit);
    if (index < -1 or (index >= 0 and @as(usize, @intCast(index)) > scan.length)) return error.IndexSizeError;
    const child = try createElement(root, name);
    errdefer dom.node_creation.destroyUninserted(child);
    try insert(root, child, scan.at);
    return child;
}

/// HTML table.insertRow: its collection order can differ from tree order.
pub fn insertRow(table: *runtime.Instance, index: i32) !*runtime.Instance {
    var scan = Scan{ .wanted = index };
    try forEach(table, .table_rows, &scan, Scan.visit);
    if (index < -1 or (index >= 0 and @as(usize, @intCast(index)) > scan.length)) return error.IndexSizeError;
    const row = try createElement(table, "tr");
    var owned_by_body = false;
    errdefer if (!owned_by_body) dom.node_creation.destroyUninserted(row);
    if (scan.length == 0) {
        var bodies = Scan{ .wanted = -1 };
        try forEach(table, .bodies, &bodies, Scan.visit);
        if (bodies.last) |body| {
            try insert(body, row, null);
        } else {
            // Steps 4.1–4.3: put the row in the new body BEFORE inserting
            // the body into the table (also observable to mutation observers).
            const body = try createElement(table, "tbody");
            errdefer dom.node_creation.destroyUninserted(body);
            try insert(body, row, null);
            owned_by_body = true;
            try insert(table, body, null);
        }
    } else {
        const reference = scan.at orelse scan.last.?;
        const parent = (try interfaces.Node.get_parentNode(reference)) orelse return error.InvalidStateError;
        try insert(parent, row, scan.at);
    }
    return row;
}

/// HTML deleteRow/deleteCell: -1 on an empty collection is a no-op.
pub fn deleteChild(root: *runtime.Instance, filter: Filter, index: i32) !void {
    var scan = Scan{ .wanted = index };
    try forEach(root, filter, &scan, Scan.visit);
    if (index < -1 or (index >= 0 and @as(usize, @intCast(index)) >= scan.length)) return error.IndexSizeError;
    if (if (index == -1) scan.last else scan.at) |child| try remove(child);
}

fn nodeBase(node: *runtime.Instance) !*dom.NodeBase {
    return dom.instance_bridge.getNodeBase(@ptrCast(node)) orelse error.InvalidStateError;
}

/// Internal mutations stay inside the calling IDL member's CEReactions scope.
pub fn insert(parent: *runtime.Instance, child: *runtime.Instance, before: ?*runtime.Instance) !void {
    _ = try dom.mutation.preInsert(try nodeBase(child), try nodeBase(parent), if (before) |node| try nodeBase(node) else null);
}

pub fn remove(child: *runtime.Instance) !void {
    try dom.mutation.remove(try nodeBase(child), false);
}

pub fn removeFirst(parent: *runtime.Instance, comptime name: []const u8) !void {
    if (try firstChildNamed(parent, name)) |child| try remove(child);
}

pub fn headInsertionPoint(table: *runtime.Instance) !?*runtime.Instance {
    var child = try interfaces.Node.get_firstChild(table);
    while (child) |current| : (child = try interfaces.Node.get_nextSibling(current)) {
        if (current.stateAs(interfaces.Element.State) != null and !isNamed(current, "caption") and !isNamed(current, "colgroup")) return current;
    }
    return null;
}

pub fn createElement(owner: *runtime.Instance, comptime name: []const u8) !*runtime.Instance {
    const document = (try interfaces.Node.get_ownerDocument(owner)) orelse return error.InvalidStateError;
    // HTML "create an element": always HTML, including in XML documents.
    return interfaces.Document.call_createElementNS(document, runtime.DOMString.initInterned("http://www.w3.org/1999/xhtml"), runtime.DOMString.initInterned(name), .notPassed());
}
