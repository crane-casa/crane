//! An ancestor Bloom filter for the style walk (GitHub #119, [rulings
//! load119-31, load119-34], (iv)): Blink's SelectorFilter
//! (core/css/selector_filter.cc) with RuleData's descendant selector
//! identifier hashes (core/css/rule_set.cc, RuleData::
//! ComputeEntirelyCoveredByBucketing and CollectDescendantSelectorIdentifierHashes),
//! read for the design. A style rule records, when its sheet is compiled,
//! up to four hashes of the ids, classes and type names its ancestor
//! compounds require (`Hashes.ofComplex`); the update walk keeps a counting
//! Bloom filter of the ids, classes and type names of the element's
//! ancestors in its tree (`Walk`); a candidate one of whose hashes the
//! filter has never seen cannot match, and is rejected before the matcher
//! walks the ancestors. On a saved espn.com copy 99.4% of the candidates
//! that reach the combinator walk are rejected so
//! (wpt-results/lanes/load119/walkprof-319b1ac79/filter_probe.mjs).
//!
//! A false negative is a wrong style, so the filter only ever rejects on a
//! hash a matching ancestor would have added:
//! - a hash comes only from a compound the selector reaches through a
//!   descendant or child combinator - an ancestor of the subject, as every
//!   compound before it is the subject, an ancestor of it or a sibling of
//!   one - never from inside :not(), :is(), :where(), :has() or
//!   :nth-child(of S);
//! - names are lowercased on both sides (a quirks-mode document compares
//!   classes and ids case-insensitively), so case only adds false
//!   positives;
//! - a selector with :host, ::slotted(), ::part(), :scope, a relative
//!   selector or an unresolved `&` records no hash: its ancestors are not
//!   the element's tree's alone;
//! - the walk holds ancestors of document-tree elements only; an element
//!   in a shadow tree uses no filter.
//!
//! A read of one element by itself has a walk of its engine's, kept from one
//! read to the next while the document does not change (engine
//! StyleEngine.readWalk; GitHub #1089).
const std = @import("std");
const builtin = @import("builtin");
const selector = @import("selector");
const infra = @import("infra");
const runtime = @import("runtime");
const NodeBase = @import("../node_base.zig").NodeBase;
const element_data = @import("../element_data.zig");

pub const Filter = infra.AncestorBloomFilter;

pub const Kind = enum(u8) { tag = 't', id = 'i', class = 'c' };

/// A name's hash for `kind`, ASCII-lowercased (FNV-1a over the kind's byte
/// and the name). Public for the tests that check what a walk's filter
/// holds (tests/html/load119_ancestor_filter_walk_test.zig).
pub fn hashOf(kind: Kind, name: []const u8) u32 {
    var h: u32 = 2166136261;
    h ^= @backingInt(kind);
    h *%= 16777619;
    for (name) |byte| {
        h ^= std.ascii.toLower(byte);
        h *%= 16777619;
    }
    return h;
}

/// The hashes a style rule's ancestors must all carry.
pub const Hashes = struct {
    items: [capacity]u32 = undefined,
    len: u8 = 0,
    /// Matching the rule may leave a mark of the tree's structure on what it
    /// looks at (selector_matching's recordPseudoClassRead, recordAdjacent):
    /// that a change among siblings, or below, may be another answer.
    leaves_marks: bool = false,

    pub const capacity = 4;

    fn add(self: *Hashes, hash: u32) void {
        if (self.len == capacity) return;
        for (self.items[0..self.len]) |known| if (known == hash) return;
        self.items[self.len] = hash;
        self.len += 1;
    }

    /// Up to four hashes of `complex`'s ancestor compounds' ids, classes
    /// and type names, nearest first; empty when it has none, or when its
    /// ancestors are not the element's tree's alone.
    pub fn ofComplex(complex: *const selector.ComplexSelector) Hashes {
        var out: Hashes = .{};
        if (complex.is_relative or !compoundAllowsFilter(&complex.compound)) return .{};
        for (complex.combinators) |*pair| if (!compoundAllowsFilter(&pair.compound)) return .{};
        for (complex.combinators) |*pair| {
            switch (pair.combinator) {
                .Descendant, .Child => {},
                // A sibling of the subject or of one of its ancestors: no
                // ancestor of it necessarily carries its names.
                .NextSibling, .SubsequentSibling => continue,
            }
            out.addNamesOf(&pair.compound);
            if (out.len == capacity) break;
        }
        if (out.len != 0) out.leaves_marks = leavesMarks(complex);
        return out;
    }

    /// The names of the root of a scope that the element of a rule is below, whose <scope-start> is `start`, and those of what is around that root: each is on an
    /// element above the rule's. None of a list, whose root has those of one of them (GitHub #2266).
    pub fn addRootOf(self: *Hashes, start: *const selector.SelectorList) void {
        if (start.selectors.len != 1) return;
        const complex = &start.selectors[0];
        if (complex.is_relative or !namesTreeAlone(&complex.compound)) return;
        for (complex.combinators) |*pair| if (!namesTreeAlone(&pair.compound)) return;
        self.addNamesOf(&complex.compound);
        for (complex.combinators) |*pair| switch (pair.combinator) {
            .Descendant, .Child => self.addNamesOf(&pair.compound),
            .NextSibling, .SubsequentSibling => {},
        };
    }

    fn addNamesOf(self: *Hashes, compound: *const selector.CompoundSelector) void {
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Id => |id| self.add(hashOf(.id, id.id)),
            .Class => |class| self.add(hashOf(.class, class.class_name)),
            .Type => |t| self.add(hashOf(.tag, t.lower_name)),
            else => {},
        };
    }

    /// Whether `filter` rules the rule out: one of its hashes is on no
    /// ancestor (Blink's SelectorFilter::FastRejectSelector).
    pub fn rejectedBy(self: *const Hashes, filter: *const Filter) bool {
        for (self.items[0..self.len]) |hash| if (!filter.mightContain(hash)) return true;
        return false;
    }
};

/// The names above one element of a document's tree, each of them: what a Debug build's check of a match asks in place of a filter, which may
/// take one name for another and is there only from the rule on at which it pays (`Walk.pays`).
pub const NamesAbove = struct {
    hashes: std.ArrayList(u32) = .empty,

    /// Null for an element out of it, as `Walk.filterFor` has no filter for one.
    pub fn of(allocator: std.mem.Allocator, node: *const NodeBase) std.mem.Allocator.Error!?NamesAbove {
        var self: NamesAbove = .{};
        errdefer self.deinit(allocator);
        var at = node.parent_node;
        while (at) |above| : (at = above.parent_node) {
            if (above.node_type == NodeBase.DOCUMENT_NODE) return self;
            const data = element_data.ofNode(above) orelse break;
            try self.hashes.append(allocator, hashOf(.tag, data.localName()));
            const id = data.idValue();
            if (id.len != 0) try self.hashes.append(allocator, hashOf(.id, id));
            var classes = std.mem.tokenizeAny(u8, data.classValue(), " \t\n\x0c\r");
            while (classes.next()) |class| try self.hashes.append(allocator, hashOf(.class, class));
        }
        self.deinit(allocator);
        return null;
    }

    pub fn deinit(self: *NamesAbove, allocator: std.mem.Allocator) void {
        self.hashes.deinit(allocator);
    }

    /// Whether one of a rule's is not among them, which cannot match then.
    pub fn lack(self: *const NamesAbove, rule: *const Hashes) bool {
        for (rule.items[0..rule.len]) |hash| if (std.mem.indexOfScalar(u32, self.hashes.items, hash) == null) return true;
        return false;
    }
};

pub fn leavesMarks(complex: *const selector.ComplexSelector) bool {
    var last: selector.nesting.Last(bool) = .{};
    return complexLeavesMarks(complex, &last);
}

fn complexLeavesMarks(complex: *const selector.ComplexSelector, last: *selector.nesting.Last(bool)) bool {
    for (complex.combinators) |*pair| switch (pair.combinator) {
        .NextSibling, .SubsequentSibling => return true,
        .Descendant, .Child => if (compoundLeavesMarks(&pair.compound, last)) return true,
    };
    return compoundLeavesMarks(&complex.compound, last);
}

fn listLeavesMarks(list: *const selector.SelectorList, last: *selector.nesting.Last(bool)) bool {
    if (last.of(list)) |known| return known;
    for (list.selectors) |*argument| if (complexLeavesMarks(argument, last)) return last.keep(list, true);
    return last.keep(list, false);
}

fn compoundLeavesMarks(compound: *const selector.CompoundSelector, last: *selector.nesting.Last(bool)) bool {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .FirstChild, .LastChild, .OnlyChild, .FirstOfType, .LastOfType, .OnlyOfType, .NthChild, .NthLastChild, .NthOfType, .NthLastOfType, .Empty, .InternalFirstInBodyOrCell, .InternalLastInCell, .InternalBlank, .Has => return true,
            .Is, .Where, .Not => |list| if (listLeavesMarks(list, last)) return true,
            else => {},
        },
        else => {},
    };
    return false;
}

/// Whether a compound leaves the selector's ancestors in the element's own
/// tree.
fn compoundAllowsFilter(compound: *const selector.CompoundSelector) bool {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoClass => |pseudo| if (pseudo.kind == .Scope) return false,
        else => {},
    };
    return namesTreeAlone(compound);
}

/// The same, where a :scope is one of the element's ancestors.
fn namesTreeAlone(compound: *const selector.CompoundSelector) bool {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .Nesting => return false,
        .PseudoElement => |pseudo| if (pseudo.argument != null or pseudo.part_names.len != 0 or std.mem.eql(u8, pseudo.name, "slotted") or std.mem.eql(u8, pseudo.name, "part")) return false,
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Host => return false,
            else => {},
        },
        else => {},
    };
    return true;
}

/// An update walk's ancestor filter (engine.updateSubtree): the ids, classes
/// and type names of the document-tree elements above the one being
/// resolved, pushed as the walk goes down in tree order and removed as it
/// leaves them (Blink's SelectorFilter::PushParent and PopParent).
pub const Walk = struct {
    allocator: std.mem.Allocator,
    /// Allocated at the first `filterFor`: an update that matches no
    /// candidate with ancestor hashes makes no 2 KB. Never inline: a safe
    /// build fills an undefined field's bytes at every construction, and
    /// the frame that held it, 4 KB then, needed a stack probe (the Linux shadow pair's
    /// geometry-read-text-3000 and same-class-3000 rows: fastMemset and
    /// zig_probe_stack, [ruling load119-42]).
    filter: ?*Filter = null,
    /// The elements whose names are in the filter, outermost first: a chain
    /// from the document element down, each the parent of the next.
    stack: std.ArrayList(Entry) = .empty,
    /// Each entry's hashes, as added (so each comes out as it went in).
    hashes: std.ArrayList(u32) = .empty,
    /// An allocation failed while the walk kept its stack: the stack may
    /// miss an ancestor of what follows, and a filter missing one rejects a
    /// rule that matches. Every later element is resolved unfiltered
    /// ([ruling load119-40]).
    off: bool = false,
    /// `pays` said so, and how many candidates it was asked of before.
    begun: bool = false,
    unfiltered: u8 = 0,
    /// Debug builds: the elements pushed, which the update adds to its
    /// document's count (engine Rare.ancestor_filter_pushes).
    pushes: if (builtin.mode == .debug) usize else void = if (builtin.mode == .debug) 0 else {},
    /// `resync`'s element ancestors, nearest first (kept for its capacity).
    chain: std.ArrayList(*NodeBase) = .empty,

    const Entry = struct { node: *NodeBase, first_hash: usize };

    /// As new, with the memory it has: the next `filterFor` begins at the
    /// document's root.
    pub fn clear(self: *Walk) void {
        while (self.stack.items.len != 0) self.pop();
        self.off = false;
        self.begun = false;
        self.unfiltered = 0;
    }

    /// Whether to ask for the filter: from the candidate on that follows the
    /// `least` first of an update with ancestor hashes. To make one is 2 KB
    /// zeroed and the names of the element's ancestors hashed, about 4,600
    /// instructions (the update of one card of twelve elements,
    /// [ruling load119-42]), and a candidate that it rejects would have walked
    /// up for some 150. So an update pays at the most twice what it had to,
    /// whatever its size: one that inserts a card, one of a page, and one of
    /// many elements here and there.
    ///
    /// A candidate whose match `leaves_marks` is worth one by itself: a rule
    /// for every other item of another list, left unrejected, has each later
    /// insertion into this one resolve all of its items again.
    pub fn pays(self: *Walk, leaves_marks: bool) bool {
        if (self.begun) return true;
        if (self.unfiltered < least and !leaves_marks) {
            self.unfiltered += 1;
            return false;
        }
        self.begun = true;
        return true;
    }

    pub const least = 32;

    pub fn deinit(self: *Walk) void {
        if (self.filter) |filter| self.allocator.destroy(filter);
        self.stack.deinit(self.allocator);
        self.hashes.deinit(self.allocator);
        self.chain.deinit(self.allocator);
    }

    /// The filter for resolving `node`: the ids, classes and type names of
    /// its element ancestors in the document tree. Null for a node out of
    /// it (a shadow tree's: its ancestors are not the walk's), whose
    /// candidates are matched unfiltered.
    ///
    /// One walk serves a whole style update, every subtree it walks in
    /// tree order, and is asked only for the elements a candidate with
    /// ancestor hashes is matched for ([ruling load119-42]; Blink keeps one
    /// SelectorFilter across a recalc, read for the idea only). The tree
    /// does not change during an update, so the stack stays its elements'
    /// chain: an element whose parent is the top, or the top's child, is
    /// answered at once; any other re-syncs the stack (`resync`).
    pub fn filterFor(self: *Walk, node: *NodeBase) ?*const Filter {
        if (self.off) return null;
        const parent = node.parent_node orelse return null;
        const filter = self.filter orelse made: {
            const made = self.allocator.create(Filter) catch {
                self.off = true;
                return null;
            };
            made.* = .init();
            self.filter = made;
            break :made made;
        };
        const len = self.stack.items.len;
        if (len != 0) {
            const top = self.stack.items[len - 1].node;
            if (top == parent) {
                if (builtin.mode == .debug) self.checkChain(parent);
                return filter;
            }
            // Tree order's usual step: down to a child of the last parent.
            if (parent.node_type == NodeBase.ELEMENT_NODE and parent.parent_node == top) {
                self.pushOne(parent) catch {
                    self.off = true;
                    return null;
                };
                if (builtin.mode == .debug) self.checkChain(parent);
                return filter;
            }
        } else if (parent.node_type == NodeBase.DOCUMENT_NODE) return filter;
        return self.resync(node);
    }

    /// Make the stack `node`'s element ancestors, outermost first, keeping
    /// the entries it shares with them: pop back to the deepest entry that
    /// is one of them, push only the missing ones. Null, and nothing
    /// changed, for a node out of the document tree.
    fn resync(self: *Walk, node: *NodeBase) ?*const Filter {
        self.chain.clearRetainingCapacity();
        var at = node.parent_node;
        while (at) |n| : (at = n.parent_node) {
            switch (n.node_type) {
                NodeBase.ELEMENT_NODE => self.chain.append(self.allocator, n) catch {
                    self.off = true;
                    return null;
                },
                NodeBase.DOCUMENT_NODE => break,
                // A shadow root or a fragment: not the document tree.
                else => return null,
            }
        } else return null; // No document at the root: a detached tree.
        const chain = self.chain.items;
        var keep: usize = 0;
        while (keep < self.stack.items.len and keep < chain.len and self.stack.items[keep].node == chain[chain.len - 1 - keep]) keep += 1;
        while (self.stack.items.len > keep) self.pop();
        var i = chain.len - keep;
        while (i > 0) {
            i -= 1;
            self.pushOne(chain[i]) catch {
                self.off = true;
                return null;
            };
        }
        return self.filter.?;
    }

    /// Debug builds: the stack is exactly `parent` and its element
    /// ancestors, outermost first - what the filter `filterFor` hands out
    /// holds. A stale entry would be a false negative.
    fn checkChain(self: *const Walk, parent: *NodeBase) void {
        var at: ?*NodeBase = parent;
        var i = self.stack.items.len;
        while (i > 0) {
            i -= 1;
            const n = at orelse @panic("the ancestor filter's stack is deeper than the element's ancestors");
            if (self.stack.items[i].node != n) @panic("the ancestor filter's stack is not the element's ancestors");
            at = n.parent_node;
        }
        const top = at orelse @panic("the ancestor filter's stack ends below no document");
        if (top.node_type != NodeBase.DOCUMENT_NODE) @panic("the ancestor filter's stack misses an ancestor of the element");
    }

    /// All or nothing: on an allocation failure the hashes list is as it
    /// was and the filter unchanged, so the stack and the filter stay in
    /// step (the caller turns the walk's filter off).
    fn pushOne(self: *Walk, node: *NodeBase) std.mem.Allocator.Error!void {
        try self.stack.ensureUnusedCapacity(self.allocator, 1);
        const first = self.hashes.items.len;
        errdefer self.hashes.shrinkRetainingCapacity(first);
        if (node.registeredInstance()) |element| if (element_data.of(element)) |data| {
            try self.hashes.append(self.allocator, hashOf(.tag, data.localName()));
            const id = data.idValue();
            if (id.len != 0) try self.hashes.append(self.allocator, hashOf(.id, id));
            var classes = std.mem.tokenizeAny(u8, data.classValue(), " \t\n\x0c\r");
            while (classes.next()) |class| try self.hashes.append(self.allocator, hashOf(.class, class));
        };
        for (self.hashes.items[first..]) |hash| self.filter.?.add(hash);
        self.stack.appendAssumeCapacity(.{ .node = node, .first_hash = first });
        if (builtin.mode == .debug) self.pushes += 1;
    }

    fn pop(self: *Walk) void {
        const entry = self.stack.pop().?;
        for (self.hashes.items[entry.first_hash..]) |hash| self.filter.?.remove(hash);
        self.hashes.shrinkRetainingCapacity(entry.first_hash);
    }
};
