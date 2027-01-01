//! Document's state is allocated from the state arena
//! (runtime.InstanceRegistry -> arena.create(InternalState)). Its classes were
//! powers of two, and one byte past a class doubled every Document's block
//! (feature queue, PERFORMANCE, 2026-10-18: createHTMLDocument x10,000 went
//! +4.58% when row 76 crossed 2048); lane nav2 batch 7 measured 2168 bytes, in
//! the 4096-byte class. Since lane perf2 batch 5 the classes are exact to 16
//! bytes up to 4 KiB: the block holds the state with less than 16 bytes to
//! spare.
//!
//! Lane perf2 batch 7: what few Documents set is the Document's rare data
//! (dom.document_rare_data), made on first use - measured over a 1-in-16
//! sample of the 0.1 worklist, 15,601 Documents: each set on at most 3.5% of
//! them, most on none (tmp/plans/perf2-evidence/batch7/document-field-counts.txt) - and
//! two fields nothing ever set are gone (the string pool, the CSP self-origin
//! fallback). The state's size is pinned exactly, in every build mode the
//! tests build (Debug: the std lists' safety lock words included,
//! docs/lessons/testing-a-std-safety-field-moves-size-pins-in-safe-builds.md).
const std = @import("std");
const builtin = @import("builtin");
const runtime = @import("runtime");
const document_state = @import("dom").document_state;
const document_internals = @import("dom").document_internals;

fn printLayout(comptime T: type) void {
    @setEvalBranchQuota(100_000);
    std.debug.print("\n{s}: {d} bytes, align {d} (mode {s})\n", .{ @typeName(T), @sizeOf(T), @alignOf(T), @tagName(builtin.mode) });
    inline for (@typeInfo(T).@"struct".field_names) |name| {
        const F = @FieldType(T, name);
        std.debug.print("  {s:<44} {d:>6} {d:>6}  {s}\n", .{ name, @offsetOf(T, name), @sizeOf(F), @typeName(F) });
    }
}

test "Document's state stays inside the arena's exact classes, its block within 16 bytes of it" {
    const size = @sizeOf(document_state.InternalState);
    try std.testing.expect(size <= 4096);
    try std.testing.expect(runtime.ArenaAllocator.heldBytes(size, @alignOf(document_state.InternalState)) - size < 16);
}

/// The fields few Documents set (the Document's rare data) and the two
/// nothing set (gone).
const rare_or_gone = .{
    "string_pool",                "csp_self_origin",
    "import_map",                 "import_map_acquired",
    "resolved_names",             "prefetch_hints",
    "frozen_base_url",            "pragma_language",
    "target_element",             "hovered_element",
    "pointed_element",            "activated_element",
    "template_owner_document",    "template_owner_generation",
    "fullscreen_element",         "pointer_lock_element",
    "picture_in_picture_element", "parser_form_associations",
    "sequential_start",
};

test "Document's state keeps none of what few Documents set: that is its rare data" {
    const T = document_state.InternalState;
    var kept: usize = 0;
    inline for (rare_or_gone) |name| {
        if (@hasField(T, name)) {
            std.debug.print("Document's state still has `{s}`\n", .{name});
            kept += 1;
        }
    }
    if (kept != 0) {
        printLayout(T);
        return error.FieldKept;
    }
}

// Lane docfree1 added the detached-root count (refcount.DocumentCounts
// .foreign_roots: a document waits for its detached trees): 1,608 -> 1,616
// bytes, the same block - the state arena's classes are exact to 16 bytes,
// and 1,608 bytes were already held in a 1,616-byte block
// (runtime.ArenaAllocator.heldBytes): no byte more per Document.
// Lane small8 (queue 177) replaced `base_uri`, a string nothing wrote (16
// bytes), with `parsed_base_url`, the document base URL kept parsed (a
// pointer, 8 bytes): 1,616 -> 1,608 bytes, still the 1,616-byte block.
// Lane nrr2 (GitHub #596) added four not restored reasons (the
// serviceworker-* ones HTML lists): the bfcache blocking details' order
// array holds one byte per reason, 1,608 -> 1,616 bytes - the same
// 1,616-byte block (measured on macOS, Debug: the test above passed with
// it), so no byte more per Document.
// Lane bind621 (GitHub #621) added the version of what a document's forms hold
// (refcount.DocumentCounts.forms: a form's controls and names stand while it
// is the same): 1,616 -> 1,624 bytes. Then three lanes at once, each measured
// against 1,624: sel667 made a hold of a node two words (dom.node_holds.Hold),
// 8 bytes less; node650 (GitHub #650) added the pointer to what the document's
// next elements are made from (dom.prepared_elements), 8 more and
// bind621 (GitHub #827) linked the live ranges, the node iterators and the
// media query lists to one another, 16 less.
//
// Then lane bind621 (GitHub #621) keeps getElementById's answer with the text
// that asked: the ID maps have a number that says whether it still stands
// (tree_ordered_map.Maps.ids_stamp), 1,608 -> 1,616 bytes, the same
// 1,616-byte block: no byte more per Document.
//
// Lane str652 (GitHub #449) took the set beside the list of a document's
// bfcache blocking details (html not_restored_reasons.BlockingDetails), which
// says it all: 1,616 -> 1,608 bytes.
//
// Lane sel667 (GitHub #953) took the table of a document's named collections
// out of its tree's maps into the caches a page makes when it first asks
// (tree_ordered_map.QueryCaches): 1,608 -> 1,576 bytes.
//
// Lane parse2 (GitHub #59) keeps which layout of the document its observers
// of boxes were asked by (refcount.DocumentCounts.boxes_asked, boxes_layout):
// 1,576 -> 1,584 bytes, the same 1,584-byte block: no byte more per Document.
//
// Lane parse2 (GitHub #312) keeps a document's `all` where its other live
// collections are, by the getter's own cache, and no more in the state:
// 1,584 -> 1,552 bytes.
//
// Lane sel667 (GitHub #1112) keeps the numbers that the document's live lists
// stand by (refcount.DocumentCounts.lists): 1,552 -> 1,584 bytes. Lane ins653
// (GitHub #1125) keeps the kinds of element of whose attributes the document's
// layout made a box (refcount.DocumentCounts.boxed_kinds), by which it is told
// of no other attribute: 1,584 -> 1,592 bytes, a 1,600-byte block.
//
// Lane bst598 keeps the array of a document's adoptedStyleSheets by its name
// (GitHub #678, style.adopted.AdoptedSheets), 8 bytes more, and the sheets of its
// shadow trees behind one word of its style engine (GitHub #1123,
// tests/dom/style_engine_size_test.zig), 24 less in a safe build: 1,592 -> 1,576
// bytes. What a page's first paints were is one word more (GitHub #2460,
// dom.paint_timing.Paints): 1,584 bytes.
//
// The pin has one line of its own, and what moved it is told above, not in
// the test's name: two lanes that move it meet in that line alone.
const pinned = 1584;

test "Document's state has the size pinned here in a safe build" {
    const T = document_state.InternalState;
    if (!std.debug.runtime_safety) return;
    // What a test hangs on its lists of ranges and of iterators is in no other build (dom.live_range_list `on_step`).
    const size = @sizeOf(T) - @sizeOf(@FieldType(document_internals.LiveObjects, "on_step")) * 2;
    if (size != pinned) {
        printLayout(T);
        std.debug.print("Document's state: {d} bytes, pinned {d}\n", .{ size, pinned });
        return error.SizePinMoved;
    }
}
