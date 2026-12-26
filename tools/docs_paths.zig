//! Which paths are documents: files that no build, no test and no gate reads.
//! One rule for whoever asks: tools/merge_gate.zig, whose evidence stands across
//! a change of documents, and a release's steps (tools/release/steps.zig), where
//! nothing else may differ between the commit that was measured and the one that
//! is released.
//!
//! std only.

const std = @import("std");
const mem = std.mem;

/// By the path alone. Markdown under src/ is a document only when no build step
/// reads it, which takes the tree (merge_gate.zig `isSrcMarkdown`, `isDocsAt`),
/// so here it is none.
pub fn isDocsPath(p: []const u8) bool {
    if (mem.startsWith(u8, p, "docs/")) return true;
    if (mem.startsWith(u8, p, ".claude/rules/")) return true;
    if (mem.endsWith(u8, p, ".md")) {
        // specs/ feeds codegen; src/ may embed a file (`isSrcMarkdown`); tests/wpt* are test inputs.
        for ([_][]const u8{ "specs/", "src/", "tests/wpt" }) |x| if (mem.startsWith(u8, p, x)) return false;
        return true;
    }
    return false;
}
