//! Freeing a node whose teardown has nothing to do (lane parse2, GitHub #680). NOT BUILT YET: every
//! node is refused for its type, and goes through its destruction chain.

const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const NodeBase = @import("node_base.zig").NodeBase;

/// What decides how a node is freed: its type and its own words.
pub const Word = enum { type, slot, rare, counts, flags, object };
pub const Words = std.EnumSet(Word);

/// The words that send `node` through its destruction chain: none for a node freed the plain way.
pub fn refusedBy(node: *const NodeBase) Words {
    _ = node;
    return .initOne(.type);
}

/// Whether every plain free is checked against its node's destruction chain.
pub const audits = builtin.mode == .debug;

/// What a node's destruction chain did that a plain free, its content released, does not do.
pub const Difference = enum { state, level, cleanup, dom_memory, document_counts, live_nodes, freed_block };
pub const Differences = std.EnumSet(Difference);

/// Run `node`'s whole destruction chain, say what it changed that a plain free would not have, and
/// put everything back.
pub fn chainDifferences(node: *NodeBase) Differences {
    _ = node;
    return .empty;
}
