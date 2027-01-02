//! CSS Nesting 1 sections 3–5: resolve parent references at rule-build time.
//! Design: WebKit CSSSelectorParser::resolveNestingParent, revision
//! 3ef14dfb5202ec892329ebc5e1667dd9d9b88c4c. The original AST stays in CSSOM;
//! an immutable counted parent view replaces & with :is(parent), or
//! :where(:scope). Matching sees the existing selector shape.
const std = @import("std");
const builtin = @import("builtin");
const invariant = @import("invariant");
const hot = invariant.hot;
const p = @import("parser.zig");
const Allocator = std.mem.Allocator;

/// A resolved parent is ONE immutable node with a plain, single-agent count.
/// Exactly two holders own counts: a style rule's resolved slot, and each
/// resolved nesting component (including a copied component). Construction
/// and a ResolutionPlan temporarily own the count destined for that slot.
/// Holders release only when their containing slot/list is freed. At zero,
/// this node alone frees both views; no unique-list path may claim them.
/// A selectorText mutation creates a new node and rebuilds descendants.
/// The authored selector AST, and therefore CSSOM serialization, is separate.
///
/// The resolution shape follows WebKit resolveNestingParent; this counted
/// storage is Crane's separately reviewed ownership design. WebKit's copy
/// constructor at revision 3ef14dfb5202ec892329ebc5e1667dd9d9b88c4c deep-copies
/// rare selector data; it is not evidence for this shared-node mechanism.
/// Storage precedent: Stylo selectors/parser.rs replace_parent_selector
/// retains parent.clone() inside Is. SelectorList derives Clone over
/// ThinArcUnion; servo_arc's ArcUnion/Arc clones increment the count.
/// Examined revision: da29a2a5c1aa17a55182c52a6ee4bc2fb04214b7.
/// Crane uses its separately approved single-agent u32 contract, not Arc.
pub const SharedList = struct {
    allocator: Allocator,
    refs: u32 = 1,
    actual: p.SelectorList,
    guarded: ?p.SelectorList = null,
    frozen: bool = false,
    /// How many selectors a walk comes to that goes into the parent's list wherever one of these names it.
    weight: u32 = 0,
    /// Whether `specificity` is known.
    is_weighed: bool = false,
    /// Of the most specific one that `&` stands for (`specificityOf`).
    specificity: p.Specificity = .{},
    signature: u64 = 0,
    /// Of one that `createPlain` made: how many bytes behind this, in its
    /// block, are the selectors of `actual`, and the text of their names,
    /// OWNED. Else 0, and none.
    behind: u32 = 0,
    names: []u8 = &.{},

    /// How often a sealed selector is looked at for a write into it: at every
    /// step in the tests and in the bug-finding runner, and in every build when
    /// its last holder lets it go ([ruling bind621-36]). That finds them all,
    /// for nobody puts the old bytes back.
    pub const Looks = enum { every_step, at_end };
    const looks: Looks = if (builtin.mode == .debug) .every_step else .at_end;

    inline fn checkHeld(self: *const SharedList, comptime when: Looks) void {
        invariant.assert(self.refs > 0 and self.frozen, @src());
        if (comptime when == .every_step) invariant.assert(self.isUnchanged(), @src());
    }

    pub fn create(allocator: Allocator, source: *const p.SelectorList, parent: ?*SharedList) Allocator.Error!*SharedList {
        if (Plain.of(source, parent != null)) |plain| return createPlain(allocator, source, parent, plain);
        const node = try allocator.create(SharedList);
        errdefer allocator.destroy(node);
        var copier: Copier = .{ .allocator = allocator, .parent = parent };
        node.* = .{ .allocator = allocator, .actual = try copier.resolve(source), .weight = copier.weight };
        errdefer node.actual.deinit();
        if (hasPseudoElementBranch(&node.actual)) {
            var guarded = try clone(allocator, &node.actual);
            errdefer guarded.deinit();
            try dropPseudoElements(allocator, &guarded);
            node.guarded = guarded;
        }
        // Seal only after every allocation and AST write has succeeded.
        node.actual.shared_owner = node;
        if (node.guarded) |*guarded| guarded.shared_owner = node;
        node.signature = node.fingerprint();
        node.frozen = true;
        return node;
    }

    /// The specificity of `view`, one of its two lists. That of the one which a rule names is found when a rule that names it is compiled, and stays: a sheet
    /// that several threads read, the browser's own, was compiled before they do.
    pub fn specificityOf(self: *SharedList, view: *const p.SelectorList) p.Specificity {
        if (view != self.named()) return view.maxSpecificity();
        if (!self.is_weighed) {
            self.specificity = view.maxSpecificity();
            self.is_weighed = true;
        }
        return self.specificity;
    }

    /// From so many selectors on a list is deep: a walk that goes into it, and into each that one of its selectors names, comes to more of them than are worth
    /// it, twice as many for each rule around it where each names its parent's twice. (Few sheets have one. So that the tests of nested rules have some, a
    /// Debug build takes those for deep that are in a few others.)
    const deep_from: u32 = if (builtin.mode == .debug) 3 else 64;

    pub fn isDeep(self: *const SharedList) callconv(hot) bool {
        return self.weight > deep_from;
    }

    /// Borrow under the caller's existing slot/component count.
    pub fn actualList(self: *SharedList) *p.SelectorList {
        self.checkHeld(looks);
        return &self.actual;
    }

    /// Copy a component's existing view without copying its parent tree.
    pub fn retainView(self: *SharedList, view: *const p.SelectorList) *p.SelectorList {
        self.checkHeld(looks);
        invariant.assert(view.shared_owner == self, @src());
        invariant.assert(view == &self.actual or (self.guarded != null and view == &self.guarded.?), @src());
        self.refs += 1;
        return @constCast(view);
    }

    /// The list that `&` stands for.
    fn named(self: *SharedList) *p.SelectorList {
        return if (self.guarded) |*guarded| guarded else &self.actual;
    }

    fn nestingView(self: *SharedList) *p.SelectorList {
        return self.retainView(self.named());
    }

    pub fn unref(self: *SharedList) void {
        self.letGo(looks);
    }

    /// `unref`, in a build that looks at it so.
    pub fn letGo(self: *SharedList, comptime when: Looks) void {
        self.checkHeld(when);
        self.refs -= 1;
        if (self.refs != 0) return;
        if (comptime when == .at_end) invariant.assert(self.isUnchanged(), @src());
        if (self.behind != 0) return self.destroyPlain();
        self.actual.deinitSharedContents(self);
        if (self.guarded) |*guarded| guarded.deinitSharedContents(self);
        self.allocator.destroy(self);
    }

    /// `create` of a list whose names are all that it has memory of its own for
    /// (`Plain`): one block, this node's, with the selectors behind it, and one
    /// for the names. A list of one class was seven (GitHub #1011).
    fn createPlain(allocator: Allocator, source: *const p.SelectorList, parent: ?*SharedList, plain: Plain) Allocator.Error!*SharedList {
        const bytes = try allocator.alignedAlloc(u8, .of(SharedList), plain.end());
        errdefer allocator.free(bytes);
        const names = try allocator.alloc(u8, plain.names);
        const node: *SharedList = @ptrCast(bytes.ptr);
        const room = plain.roomIn(bytes);
        var copier: PlainCopier = .{ .names = names, .room = room, .parent = parent };
        for (source.selectors, room.complexes) |*from, *to| copier.complex(from, to);
        node.* = .{
            .allocator = allocator,
            .actual = .{ .selectors = room.complexes, .allocator = p.owners_memory },
            .behind = @intCast(bytes.len - @sizeOf(SharedList)),
            .names = names,
            .weight = copier.weight +| @as(u32, @truncate(source.selectors.len)),
        };
        node.actual.shared_owner = node;
        node.signature = node.fingerprint();
        node.frozen = true;
        return node;
    }

    fn destroyPlain(self: *SharedList) void {
        const allocator = self.allocator;
        // What refers to the parent's list, which is counted.
        for (self.actual.selectors) |*complex| {
            for (complex.compound.simple_selectors) |*simple| simple.deinit(allocator);
            for (complex.combinators) |*pair| for (pair.compound.simple_selectors) |*simple| simple.deinit(allocator);
        }
        allocator.free(self.names);
        allocator.free(self.block());
    }

    fn block(self: *const SharedList) []align(@alignOf(SharedList)) u8 {
        const bytes: [*]align(@alignOf(SharedList)) u8 = @ptrCast(@constCast(self));
        return bytes[0 .. @sizeOf(SharedList) + self.behind];
    }

    /// Whether nobody wrote into it since it was sealed. Shared ancestor
    /// nodes are identified, never traversed: checking a node is linear in
    /// that node's OWN AST, even when two components share the same parent.
    pub fn isUnchanged(self: *const SharedList) bool {
        return self.frozen and self.signature == self.fingerprint();
    }

    fn fingerprint(self: *const SharedList) u64 {
        var hash = std.hash.Wyhash.init(0);
        if (self.behind != 0) {
            // The bytes of both blocks, what is between two fields too: it is as it was left.
            hash.update(std.mem.asBytes(&self.actual.selectors));
            hash.update(self.names);
            hash.update(self.block()[@sizeOf(SharedList)..]);
            return hash.final();
        }
        hashList(&hash, &self.actual);
        if (self.guarded) |*guarded| hashList(&hash, guarded);
        return hash.final();
    }
};

/// What a walk of selectors found in the last list that it was in of those that `&` stands for and that are deep. Each of these is in the next one, so a walk
/// that is done with one and comes to a list again comes to that one: and a rule that names its parent's list twice has it in two places, where a walk that
/// goes into both has twice the work for each rule around it (GitHub #2665). One that is not deep is gone into each time: that is less than to keep it.
pub fn Last(comptime Found: type) type {
    return struct {
        /// Null, and `found` is not written, until it was in one.
        list: ?*const p.SelectorList = null,
        found: Found = undefined,

        /// What was found in `list`, if that is the last one.
        pub fn of(self: *const @This(), list: *const p.SelectorList) callconv(hot) ?Found {
            return if (self.list == list) self.found else null;
        }

        /// `found` in `list`, which is the last one from here on if it is deep.
        pub fn keep(self: *@This(), list: *const p.SelectorList, found: Found) callconv(hot) Found {
            if (list.isDeep()) self.* = .{ .list = list, .found = found };
            return found;
        }
    };
}

/// How much a list is made of, all of whose selectors are names, `*`, `&` and pseudo-classes with no argument.
const Plain = struct {
    complexes: usize,
    pairs: usize = 0,
    simples: usize = 0,
    names: usize = 0,

    /// Null for any other. `resolves`: `&` stands for a list, not for :scope.
    fn of(list: *const p.SelectorList, resolves: bool) ?Plain {
        var self: Plain = .{ .complexes = list.selectors.len };
        for (list.selectors) |*complex| {
            if (complex.is_relative or !self.count(&complex.compound, resolves)) return null;
            for (complex.combinators) |*pair| if (!self.count(&pair.compound, resolves)) return null;
            self.pairs += complex.combinators.len;
        }
        return self;
    }

    fn count(self: *Plain, compound: *const p.CompoundSelector, resolves: bool) bool {
        self.simples += compound.simple_selectors.len;
        for (compound.simple_selectors) |*simple| switch (simple.*) {
            .Universal => {},
            .Nesting => if (!resolves) return false,
            .Type => |one| self.names += one.tag_name.len + if (one.lower_name.ptr == one.tag_name.ptr) 0 else one.lower_name.len,
            .Class => |one| self.names += one.class_name.len,
            .Id => |one| self.names += one.id.len,
            .PseudoClass => |one| switch (one.kind) {
                .Is, .Where, .Not, .Has, .Host, .Lang, .ActiveViewTransitionType, .State, .NthChild, .NthLastChild, .NthOfType, .NthLastOfType => return false,
                else => {},
            },
            else => return false,
        };
        return true;
    }

    const Room = struct { complexes: []p.ComplexSelector, pairs: []p.CombinatorPair, simples: []p.SimpleSelector };

    fn pairsAt(self: Plain) usize {
        const complexes = comptime std.mem.alignForward(usize, @sizeOf(SharedList), @alignOf(p.ComplexSelector));
        return std.mem.alignForward(usize, complexes + self.complexes * @sizeOf(p.ComplexSelector), @alignOf(p.CombinatorPair));
    }

    fn simplesAt(self: Plain) usize {
        return std.mem.alignForward(usize, self.pairsAt() + self.pairs * @sizeOf(p.CombinatorPair), @alignOf(p.SimpleSelector));
    }

    fn end(self: Plain) usize {
        return self.simplesAt() + self.simples * @sizeOf(p.SimpleSelector);
    }

    fn roomIn(self: Plain, bytes: []align(@alignOf(SharedList)) u8) Room {
        const complexes = comptime std.mem.alignForward(usize, @sizeOf(SharedList), @alignOf(p.ComplexSelector));
        return .{
            .complexes = @as([*]p.ComplexSelector, @ptrCast(@alignCast(bytes.ptr + complexes)))[0..self.complexes],
            .pairs = @as([*]p.CombinatorPair, @ptrCast(@alignCast(bytes.ptr + self.pairsAt())))[0..self.pairs],
            .simples = @as([*]p.SimpleSelector, @ptrCast(@alignCast(bytes.ptr + self.simplesAt())))[0..self.simples],
        };
    }
};

/// `Copier` of a plain list, into the room that was counted for it.
const PlainCopier = struct {
    names: []u8,
    room: Plain.Room,
    parent: ?*SharedList,
    said: usize = 0,
    pairs: usize = 0,
    simples: usize = 0,
    /// `SharedList.weight` of the parents that were named so far.
    weight: u32 = 0,

    fn complex(self: *PlainCopier, from: *const p.ComplexSelector, to: *p.ComplexSelector) void {
        to.* = from.*;
        to.compound = self.compound(&from.compound);
        const pairs = self.room.pairs[self.pairs..][0..from.combinators.len];
        self.pairs += pairs.len;
        for (from.combinators, pairs) |*pair, *copy| copy.* = .{ .combinator = pair.combinator, .compound = self.compound(&pair.compound) };
        // (What is known of it as a whole asks its names, which are the same.)
        to.combinators = pairs;
    }

    fn compound(self: *PlainCopier, from: *const p.CompoundSelector) p.CompoundSelector {
        const simples = self.room.simples[self.simples..][0..from.simple_selectors.len];
        self.simples += simples.len;
        for (from.simple_selectors, simples) |*simple, *copy| copy.* = switch (simple.*) {
            .Nesting => parent: {
                self.weight +|= self.parent.?.weight;
                break :parent .{ .PseudoClass = .{ .kind = .{ .Is = self.parent.?.nestingView() } } };
            },
            .Type => |one| type_selector: {
                const written = self.say(one.tag_name);
                break :type_selector .{ .Type = .{ .tag_name = written, .lower_name = if (one.lower_name.ptr == one.tag_name.ptr) written else self.say(one.lower_name), .namespace = one.namespace } };
            },
            .Class => |one| .{ .Class = .{ .class_name = self.say(one.class_name) } },
            .Id => |one| .{ .Id = .{ .id = self.say(one.id) } },
            .Universal, .PseudoClass => simple.*,
            else => invariant.fail(@src(), "a list that was counted as plain is not"),
        };
        return .{ .simple_selectors = simples, .active_hover_quirk = from.active_hover_quirk };
    }

    fn say(self: *PlainCopier, text: []const u8) []const u8 {
        const copy = self.names[self.said..][0..text.len];
        @memcpy(copy, text);
        self.said += text.len;
        return copy;
    }
};

fn hashList(hash: *std.hash.Wyhash, list: *const p.SelectorList) void {
    std.hash.autoHashStrat(hash, list.*, .Shallow);
    for (list.strings) |text| hash.update(text);
    for (list.selectors) |*complex| {
        std.hash.autoHashStrat(hash, complex.*, .Shallow);
        hashCompound(hash, &complex.compound);
        for (complex.combinators) |*pair| {
            std.hash.autoHashStrat(hash, pair.*, .Shallow);
            hashCompound(hash, &pair.compound);
        }
    }
}

fn hashChild(hash: *std.hash.Wyhash, list: *const p.SelectorList) void {
    if (list.shared_owner != null) {
        std.hash.autoHashStrat(hash, list, .Shallow);
    } else hashList(hash, list);
}

fn hashCompound(hash: *std.hash.Wyhash, compound: *const p.CompoundSelector) void {
    std.hash.autoHashStrat(hash, compound.*, .Shallow);
    for (compound.simple_selectors) |simple| {
        std.hash.autoHashStrat(hash, simple, .Shallow);
        switch (simple) {
            .Attribute => |attribute| std.hash.autoHashStrat(hash, attribute.*, .Shallow),
            .NamespacedAttribute => |attribute| std.hash.autoHashStrat(hash, attribute.*, .Shallow),
            .PseudoClass => |pseudo| switch (pseudo.kind) {
                .Is, .Where, .Not, .Has => |list| hashChild(hash, list),
                .Host => |maybe| if (maybe) |list| hashChild(hash, list),
                .NthChild, .NthLastChild => |pattern| if (pattern.of) |list| hashChild(hash, list),
                .Lang, .ActiveViewTransitionType => |texts| for (texts) |text| hash.update(text),
                else => {},
            },
            .PseudoElement => |pseudo| {
                std.hash.autoHashStrat(hash, pseudo.*, .Shallow);
                if (pseudo.argument) |list| hashChild(hash, list);
                for (pseudo.part_names) |text| hash.update(text);
                if (pseudo.name_argument) |text| hash.update(text);
                for (pseudo.class_arguments) |text| hash.update(text);
            },
            else => {},
        }
    }
}

fn pseudoElementBranch(complex: *const p.ComplexSelector) bool {
    if (complex.compound.hasPseudoElement()) return true;
    for (complex.combinators) |*pair| if (pair.compound.hasPseudoElement()) return true;
    return false;
}

fn hasPseudoElementBranch(list: *const p.SelectorList) bool {
    for (list.selectors) |*complex| if (pseudoElementBranch(complex)) return true;
    return false;
}

/// Nesting 1 section 4: `&` "cannot represent pseudo-elements (identical to
/// the behavior of the :is() pseudo-class)", whose list drops what is not
/// valid in it: such a selector matches nothing, and has no part in the
/// specificity (WPT contextually-invalid-selectors-001.html: Chrome, Firefox
/// and Safari).
fn dropPseudoElements(allocator: Allocator, list: *p.SelectorList) Allocator.Error!void {
    invariant.assert(list.shared_owner == null, @src());
    var valid: usize = 0;
    for (list.selectors) |*complex| {
        if (!pseudoElementBranch(complex)) valid += 1;
    }
    const kept = try allocator.alloc(p.ComplexSelector, @max(valid, 1));
    if (valid == 0) {
        errdefer allocator.free(kept);
        kept[0] = try nothing(allocator);
    }
    var at: usize = 0;
    for (list.selectors) |*complex| if (pseudoElementBranch(complex)) complex.deinit(allocator) else {
        kept[at] = complex.*;
        at += 1;
    };
    allocator.free(list.selectors);
    list.selectors = kept;
}

/// `:not(*)`, which matches nothing and has no specificity.
fn nothing(allocator: Allocator) Allocator.Error!p.ComplexSelector {
    const guard = try falseGuard(allocator);
    errdefer guard.releaseBoxed();
    const simples = try allocator.alloc(p.SimpleSelector, 1);
    simples[0] = .{ .PseudoClass = .{ .kind = .{ .Not = guard } } };
    return .{ .compound = .{ .simple_selectors = simples }, .combinators = &.{} };
}

fn falseGuard(allocator: Allocator) Allocator.Error!*p.SelectorList {
    const guard = try allocator.create(p.SelectorList);
    errdefer allocator.destroy(guard); // Uninitialized until the final assignment.
    const selectors = try allocator.alloc(p.ComplexSelector, 1);
    errdefer allocator.free(selectors);
    const simples = try allocator.alloc(p.SimpleSelector, 1);
    errdefer allocator.free(simples);
    simples[0] = .{ .Universal = .{} };
    selectors[0] = .{ .compound = .{ .simple_selectors = simples }, .combinators = &.{} };
    guard.* = .{ .allocator = allocator, .selectors = selectors };
    return guard;
}

pub fn contains(list: *const p.SelectorList) bool {
    return containsKind(list, .nesting);
}

const Search = enum { nesting, scope, has };

fn containsKind(list: *const p.SelectorList, kind: Search) bool {
    var last: Last(bool) = .{};
    return listContains(list, kind, &last);
}

fn listContains(list: *const p.SelectorList, kind: Search, last: *Last(bool)) bool {
    if (last.of(list)) |known| return known;
    for (list.selectors) |*complex| if (complexContains(complex, kind, last)) return last.keep(list, true);
    return last.keep(list, false);
}

pub fn containsScope(complex: *const p.ComplexSelector) bool {
    var last: Last(bool) = .{};
    return complexContains(complex, .scope, &last);
}

/// Where the root of a scope is that a selector in an @scope rule names, beside the element that the selector is for (Cascade 6 3.5.1, 3.5.3).
pub const RootPlace = enum(u8) {
    /// Not said, or not in every branch of it: `.a:not(:scope)`.
    unknown,
    /// The element is the root: `:scope`, `&.a`.
    subject,
    /// The element is below the root: `.a` with the anchor that such a selector has, `:scope > .a`, or the `.b` of `.a { & .b { } }`. (A `:scope` of another
    /// compound is an element before this one in the tree, and the root of a scope that an element is in is around it.)
    above,
};

pub fn rootPlace(complex: *const p.ComplexSelector) RootPlace {
    var last: Last(RootPlace) = .{};
    return complexRootPlace(complex, &last);
}

fn complexRootPlace(complex: *const p.ComplexSelector, last: *Last(RootPlace)) RootPlace {
    for (complex.combinators) |*pair| if (compoundRootPlace(&pair.compound, last) != .unknown) return .above;
    return compoundRootPlace(&complex.compound, last);
}

fn compoundRootPlace(compound: *const p.CompoundSelector, last: *Last(RootPlace)) RootPlace {
    for (compound.simple_selectors) |*simple| switch (simple.*) {
        .PseudoClass => |*pseudo| switch (pseudo.kind) {
            .Scope => return .subject,
            .Is, .Where => |list| {
                const place = listRootPlace(list, last);
                if (place != .unknown) return place;
            },
            else => {},
        },
        else => {},
    };
    return .unknown;
}

/// The place that each selector of `list` says, where they all say one.
fn listRootPlace(list: *const p.SelectorList, last: *Last(RootPlace)) RootPlace {
    if (last.of(list)) |known| return known;
    var place: ?RootPlace = null;
    for (list.selectors) |*each| {
        const said = complexRootPlace(each, last);
        if (place != null and place.? != said) return last.keep(list, .unknown);
        place = said;
    }
    return last.keep(list, place orelse .unknown);
}

/// Whether `compound` names a `:scope` anywhere in it.
pub fn compoundContainsScope(compound: *const p.CompoundSelector) bool {
    var last: Last(bool) = .{};
    return compoundContains(compound, .scope, &last);
}

fn complexContains(complex: *const p.ComplexSelector, kind: Search, last: *Last(bool)) bool {
    if (compoundContains(&complex.compound, kind, last)) return true;
    for (complex.combinators) |*pair| if (compoundContains(&pair.compound, kind, last)) return true;
    return false;
}

fn compoundContains(compound: *const p.CompoundSelector, kind: Search, last: *Last(bool)) bool {
    for (compound.simple_selectors) |simple| switch (simple) {
        .Nesting => if (kind == .nesting) return true,
        .PseudoClass => |pseudo| switch (pseudo.kind) {
            .Scope => if (kind == .scope) return true,
            .Is, .Where, .Not => |list| if (listContains(list, kind, last)) return true,
            .Has => |list| if (kind == .has or listContains(list, kind, last)) return true,
            .Host => |maybe| if (maybe) |list| if (listContains(list, kind, last)) return true,
            .NthChild, .NthLastChild => |pattern| if (pattern.of) |list| if (listContains(list, kind, last)) return true,
            else => {},
        },
        .PseudoElement => |pseudo| if (pseudo.argument) |list| if (listContains(list, kind, last)) return true,
        else => {},
    };
    return false;
}

/// The returned unique root owns its names and holds shared references to
/// parent nodes. Standalone callers can provide an unshared parent list;
/// production rule models provide their counted resolved slot.
pub fn resolve(allocator: Allocator, source: *const p.SelectorList, parent: ?*const p.SelectorList) Allocator.Error!p.SelectorList {
    const list = parent orelse return resolveWithParent(allocator, source, null);
    if (list.shared_owner) |owner| return resolveWithParent(allocator, source, owner);
    const owner = try SharedList.create(allocator, list, null);
    defer owner.unref();
    return resolveWithParent(allocator, source, owner);
}

fn resolveWithParent(allocator: Allocator, source: *const p.SelectorList, parent: ?*SharedList) Allocator.Error!p.SelectorList {
    var copier = Copier{ .allocator = allocator, .parent = parent };
    return copier.resolve(source);
}

/// CSSNestedDeclarations takes the parent's actual selector list, without
/// wrapping it in :is(): individual specificity and pseudo-elements remain.
pub fn clone(allocator: Allocator, source: *const p.SelectorList) Allocator.Error!p.SelectorList {
    return resolve(allocator, source, null);
}

/// A zero-specificity scope reference, also used for DOM's top-level &.
pub fn scopeReference(allocator: Allocator) Allocator.Error!p.SimpleSelector {
    const simples = try allocator.alloc(p.SimpleSelector, 1);
    errdefer allocator.free(simples);
    simples[0] = .{ .PseudoClass = .{ .kind = .Scope } };
    const selectors = try allocator.alloc(p.ComplexSelector, 1);
    errdefer allocator.free(selectors);
    selectors[0] = .{ .compound = .{ .simple_selectors = simples }, .combinators = &.{} };
    const list = try allocator.create(p.SelectorList);
    list.* = .{ .allocator = allocator, .selectors = selectors };
    return .{ .PseudoClass = .{ .kind = .{ .Where = list } } };
}

const Copier = struct {
    allocator: Allocator,
    parent: ?*SharedList,
    strings: std.ArrayList([]u8) = .empty,
    /// What is copied is in a `:has()`.
    in_has: bool = false,
    /// `SharedList.weight` of what was copied.
    weight: u32 = 0,

    /// A copy of `source` with the names that it has. Nothing is the copier's any more.
    fn resolve(self: *Copier, source: *const p.SelectorList) Allocator.Error!p.SelectorList {
        defer self.deinit();
        self.weight = @truncate(source.selectors.len);
        var result = try self.copyList(source);
        errdefer result.deinit();
        result.strings = try self.strings.toOwnedSlice(self.allocator);
        return result;
    }

    fn deinit(self: *Copier) void {
        for (self.strings.items) |text| self.allocator.free(text);
        self.strings.deinit(self.allocator);
    }

    fn string(self: *Copier, text: []const u8) Allocator.Error![]const u8 {
        const owned = try self.allocator.dupe(u8, text);
        errdefer self.allocator.free(owned);
        try self.strings.append(self.allocator, owned);
        return owned;
    }

    fn copyList(self: *Copier, source: *const p.SelectorList) Allocator.Error!p.SelectorList {
        const selectors = try self.allocator.alloc(p.ComplexSelector, source.selectors.len);
        errdefer self.allocator.free(selectors);
        var initialized: usize = 0;
        errdefer for (selectors[0..initialized]) |*complex| complex.deinit(self.allocator);
        for (source.selectors, 0..) |*complex, i| {
            selectors[i] = try self.copyComplex(complex);
            initialized += 1;
        }
        return .{ .allocator = self.allocator, .selectors = selectors };
    }

    fn boxed(self: *Copier, source: *const p.SelectorList) Allocator.Error!*p.SelectorList {
        if (source.shared_owner) |owner| {
            self.weight +|= owner.weight;
            return owner.retainView(source);
        }
        const owned = try self.allocator.create(p.SelectorList);
        errdefer self.allocator.destroy(owned);
        owned.* = try self.copyList(source);
        return owned;
    }

    fn copyComplex(self: *Copier, source: *const p.ComplexSelector) Allocator.Error!p.ComplexSelector {
        var result = source.*;
        result.compound = try self.copyCompound(&source.compound);
        errdefer result.compound.deinit(self.allocator);
        result.combinators = try self.allocator.alloc(p.CombinatorPair, source.combinators.len);
        errdefer self.allocator.free(result.combinators);
        var initialized: usize = 0;
        errdefer for (result.combinators[0..initialized]) |*pair| pair.compound.deinit(self.allocator);
        for (source.combinators, 0..) |*pair, i| {
            result.combinators[i] = .{ .combinator = pair.combinator, .compound = try self.copyCompound(&pair.compound) };
            initialized += 1;
        }
        result.computeBacktrackingInfo();
        return result;
    }

    fn copyCompound(self: *Copier, source: *const p.CompoundSelector) Allocator.Error!p.CompoundSelector {
        const simples = try self.allocator.alloc(p.SimpleSelector, source.simple_selectors.len);
        errdefer self.allocator.free(simples);
        var initialized: usize = 0;
        errdefer for (simples[0..initialized]) |*simple| simple.deinit(self.allocator);
        for (source.simple_selectors, 0..) |simple, i| {
            simples[i] = try self.copySimple(simple);
            initialized += 1;
        }
        return .{ .simple_selectors = simples, .active_hover_quirk = source.active_hover_quirk };
    }

    fn copySimple(self: *Copier, source: p.SimpleSelector) Allocator.Error!p.SimpleSelector {
        return switch (source) {
            .Nesting => if (self.parent) |parent| parent: {
                if (self.in_has and containsKind(&parent.actual, .has)) break :parent .{ .PseudoClass = .{ .kind = .{ .Is = try self.withoutHas(parent) } } };
                self.weight +|= parent.weight;
                break :parent .{ .PseudoClass = .{ .kind = .{ .Is = parent.nestingView() } } };
            } else try scopeReference(self.allocator),
            .Universal => source,
            .Type => |t| .{ .Type = .{ .tag_name = try self.string(t.tag_name), .lower_name = try self.string(t.lower_name), .namespace = t.namespace } },
            .Class => |c| .{ .Class = .{ .class_name = try self.string(c.class_name) } },
            .Id => |id| .{ .Id = .{ .id = try self.string(id.id) } },
            .NamespaceURI => |ns| .{ .NamespaceURI = .{ .uri = try self.string(ns.uri) } },
            .Attribute => |attribute| blk: {
                const box = try self.allocator.create(p.AttributeSelector);
                errdefer self.allocator.destroy(box);
                box.* = try self.copyAttribute(attribute.*);
                break :blk .{ .Attribute = box };
            },
            .NamespacedAttribute => |source_box| blk: {
                const box = try self.allocator.create(@typeInfo(@FieldType(p.SimpleSelector, "NamespacedAttribute")).pointer.child);
                errdefer self.allocator.destroy(box);
                box.* = .{ .uri = try self.string(source_box.uri), .attribute = try self.copyAttribute(source_box.attribute) };
                break :blk .{ .NamespacedAttribute = box };
            },
            .PseudoClass => |pseudo| .{ .PseudoClass = .{ .kind = try self.pseudoClass(pseudo.kind) } },
            .PseudoElement => |pseudo| blk: {
                if (pseudo.isStatic()) break :blk source;
                var result = p.PseudoElementSelector{ .name = try self.string(pseudo.name) };
                errdefer result.deinit(self.allocator);
                if (pseudo.argument) |argument| result.argument = try self.boxed(argument);
                const names = try self.allocator.alloc([]const u8, pseudo.part_names.len);
                result.part_names = names;
                for (pseudo.part_names, 0..) |name, i| names[i] = try self.string(name);
                if (pseudo.name_argument) |name| result.name_argument = try self.string(name);
                if (pseudo.class_arguments.len != 0) {
                    const classes = try self.allocator.alloc([]const u8, pseudo.class_arguments.len);
                    result.class_arguments = classes;
                    for (pseudo.class_arguments, 0..) |name, i| classes[i] = try self.string(name);
                }
                const box = try self.allocator.create(p.PseudoElementSelector);
                box.* = result;
                break :blk .{ .PseudoElement = box };
            },
        };
    }

    /// The list that `&` stands for in a `:has()`, which holds no other one (Selectors 4 4.5): what has one in it matches nothing, as in the list of an `:is()` there.
    fn withoutHas(self: *Copier, parent: *SharedList) Allocator.Error!*p.SelectorList {
        const whole = if (parent.guarded) |*guarded| guarded else &parent.actual;
        const valid = try self.allocator.alloc(p.ComplexSelector, whole.selectors.len);
        defer self.allocator.free(valid);
        var count: usize = 0;
        var last: Last(bool) = .{};
        for (whole.selectors) |*complex| if (!complexContains(complex, .has, &last)) {
            valid[count] = complex.*;
            count += 1;
        };
        const list = try self.allocator.create(p.SelectorList);
        errdefer self.allocator.destroy(list);
        if (count != 0) {
            list.* = try self.copyList(&.{ .allocator = self.allocator, .selectors = valid[0..count] });
            return list;
        }
        const selectors = try self.allocator.alloc(p.ComplexSelector, 1);
        errdefer self.allocator.free(selectors);
        selectors[0] = try nothing(self.allocator);
        list.* = .{ .allocator = self.allocator, .selectors = selectors };
        return list;
    }

    fn copyAttribute(self: *Copier, source: p.AttributeSelector) Allocator.Error!p.AttributeSelector {
        var result = source;
        result.name = try self.string(source.name);
        result.lower_name = try self.string(source.lower_name);
        result.matcher = switch (source.matcher) {
            .Presence => .Presence,
            inline else => |m, tag| @unionInit(p.AttributeMatcher, @tagName(tag), .{ .value = try self.string(m.value) }),
        };
        return result;
    }

    fn pseudoClass(self: *Copier, source: p.PseudoClassKind) Allocator.Error!p.PseudoClassKind {
        return switch (source) {
            inline .Is, .Where, .Not => |list, tag| @unionInit(p.PseudoClassKind, @tagName(tag), try self.boxed(list)),
            .Has => |list| blk: {
                const outer = self.in_has;
                self.in_has = true;
                defer self.in_has = outer;
                break :blk .{ .Has = try self.boxed(list) };
            },
            .Host => |maybe| .{ .Host = if (maybe) |list| try self.boxed(list) else null },
            inline .NthChild, .NthLastChild => |pattern, tag| blk: {
                var result = pattern;
                if (pattern.of) |list| result.of = try self.boxed(list);
                break :blk @unionInit(p.PseudoClassKind, @tagName(tag), result);
            },
            inline .Lang, .ActiveViewTransitionType => |texts, tag| blk: {
                const owned = try self.allocator.alloc([]const u8, texts.len);
                errdefer self.allocator.free(owned);
                for (texts, 0..) |text, i| owned[i] = try self.string(text);
                break :blk @unionInit(p.PseudoClassKind, @tagName(tag), owned);
            },
            .State => |name| .{ .State = try self.string(name) },
            else => source,
        };
    }
};
