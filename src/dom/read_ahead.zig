//! The nodes that a walk comes to next, asked for before it is there (GitHub #1995).
//!
//! A tree is a list of addresses, each of which is in the node before. A walk that goes from node to node has one read of memory under way
//! at a time, and waits for each. A tree that dies was most often left alone for a while and is in no cache: to free it was little but waiting.

const builtin = @import("builtin");
const node_base = @import("node_base.zig");
const NodeBase = node_base.NodeBase;
const hot = @import("invariant").hot;

/// Whether the walk that frees has its scout: on x86-64 alone. Counted in release programs by turns on December 31, 2026, with the scout beside
/// without it: cycles of `parser.dom-parser`, `parser.inner-html-large` and `dom.inner-html-set` of tests/perf, the middle of the rounds.
///
/// | | instructions | cycles |
/// |---|---|---|
/// | x86-64 (2 MB of cache a core) | +1.1, +1.0, +0.9 % | -19.7, -12.9, -4.1 % |
/// | arm64, Cortex-X925 | +2.3, +2.8, +2.4 % | 0.0, -2.6, -0.6 % |
/// | arm64, Cortex-A725 | +2.2, +2.7, +2.4 % | +2.0, +7.9, +3.5 % |
///
/// Why the arm64 cores gain nothing was not looked for. An Apple processor was not asked, and is as the other arm64 ones here.
pub const scouts = builtin.cpu.arch == .x86_64;

/// Who goes before the walk that frees a tree from its end, each child before its parent (dom.tree_teardown). That walk may take the nodes in no
/// other order, and finds the next one in the one that it frees. The scout goes the same way some nodes earlier, reads the links alone, and asks
/// for what the end of each node will read and write. So the reads of several nodes are under way at once, and the scout itself waits for
/// one at the most, while the walk has nodes to free that are there already.
///
/// It stands on a node that the walk has not come to, so the node stands too. It goes onto the root of no tree: a shadow root goes with its
/// host and a template's contents with the template, past this. While the walk is in such a tree the scout goes on outside, or along in it
/// where it stood nowhere.
///
/// The other walk over such a tree weighs it (`measureUpTo`), and may take the nodes in any order. With many of them at hand at once, as a
/// collector marks (C.-Y. Cher, A. L. Hosking and T. N. Vijaykumar, "Software Prefetching for Mark-Sweep Garbage Collection", ASPLOS 2004), it
/// took 4 to 5 % more of all instructions of two parsers' pages, and no fewer cycles beside the scout.
pub const Scout = struct {
    /// Where it stands, unless `lead` is 0.
    at: *NodeBase = undefined,
    /// How many nodes the walk has to pass before it is there, or fewer.
    lead: usize = 0,

    const far = 8;

    /// The walk frees `node` now, which has no child left. Nothing where there is no scout.
    pub fn passes(self: *Scout, node: *NodeBase) callconv(hot) void {
        if (comptime scouts) self.goOn(node);
    }

    /// `passes`, on every processor: for the test.
    pub fn goOn(self: *Scout, node: *NodeBase) callconv(hot) void {
        if (self.lead == 0 or self.at == node) return self.begin(node);
        const next = before(self.at) orelse {
            self.lead -= 1;
            return;
        };
        askForEnd(next);
        self.at = next;
    }

    noinline fn begin(self: *Scout, node: *NodeBase) void {
        self.at = node;
        self.lead = 0;
        while (self.lead < far) : (self.lead += 1) {
            self.at = before(self.at) orelse return;
            askForEnd(self.at);
        }
    }

    /// The node that goes after `node`; null behind the last one below the root.
    fn before(node: *const NodeBase) callconv(hot) ?*NodeBase {
        var next = node.previousSibling() orelse {
            const parent = node.parent_node orelse return null;
            return if (parent.parent_node == null) null else parent;
        };
        while (next.lastChild()) |child| next = child;
        return next;
    }
};

/// What the end of `node`, whose links are here, reads and writes beside them: its Instance, the rest of its State, and the block of a text. (Each
/// is a hint to the processor.)
fn askForEnd(node: *NodeBase) callconv(hot) void {
    if (node.registeredInstance()) |instance| @prefetch(instance, .{ .rw = .write });
    @prefetch(@as([*]const u8, @ptrCast(node)) + @sizeOf(NodeBase) - 1, .{ .rw = .write });
    if (node.child_facts.leaf) @import("character_data.zig").Data.askForBlock(node);
}
