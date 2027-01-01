//! A select that shows its options in rows, one below the other, and scrolls them (HTML 15.5.16, "as a list box"; GitHub #1403).
//!
//! It is a block container that scrolls, with the boxes of its options, of its groups and of what else is in it (box_tree.zig
//! `HtmlRole.list_box`), and two things are its own. It is as high as the number of rows that its `size` says, each as high as the highest option or label
//! of a group: "the height necessary to contain as many rows for items as given by the element's display size", of which the text does not say how
//! high one is. Chrome 160 and Firefox 162 have it so; in Safari 27.3 a row is as high as a line of the select's font. And its natural width has the room of
//! a scrollbar in it, as Chrome's has where its scrollbars are seen. It takes that from nobody here: the rows are as wide as the box, as they are in the three
//! browsers where scrollbars are laid over the contents.

const block = @import("block.zig");
const box_tree = @import("box_tree.zig");
const text_metrics = @import("text_metrics.zig");

const Index = box_tree.Index;
const Tree = box_tree.Tree;

/// What its natural width has beside its widest row: the room of a scrollbar, unless the page draws the box (`appearance: base-select`), which scrolls
/// without one then as anything else does.
pub fn beside(box: *const box_tree.Box) f64 {
    return if (block.crossesLines(box.style)) 0 else besideLines(box);
}

/// The same of its lines, whichever way they go: one whose lines go down is as much higher.
pub fn besideLines(box: *const box_tree.Box) f64 {
    return if (box.html_role == .list_box and !box.style.base_select) 15 else 0;
}

/// How high the content box of list box `index` is where nothing says its height, once what is in it is laid out: how wide, where its lines go down.
pub fn heightOf(tree: *const Tree, index: Index) f64 {
    var highest: f64 = 0;
    // With `field-sizing: content` it is as high as all of them (fitted.zig), as in Chrome 160 and Firefox 162.
    var count: f64 = 0;
    var at = tree.get(index).first_child;
    while (at != box_tree.none) {
        const box = tree.get(at);
        const is_row = box.html_role == .option or box.html_role == .drawn_option or box.html_role == .group_label;
        // (What is positioned is in no row.)
        if (box.out_of_flow.isPositioned()) {} else if (is_row) {
            highest = @max(highest, box.height);
            count += 1;
        } else if (box.first_child != box_tree.none and box.html_role != .list_box) {
            at = box.first_child;
            continue;
        }
        while (tree.get(at).next_sibling == box_tree.none) {
            at = tree.get(at).parent;
            if (at == index) return if (highest == 0) heightOfNone(tree, index) else (if (tree.get(index).style.fits_contents) count else rowsOf(tree, index)) * highest;
        }
        at = tree.get(at).next_sibling;
    }
    return heightOfNone(tree, index);
}

/// ... of one with no option that is displayed, or with size containment, "as if [it] were empty" (CSS Contain 2 3.2): a row is a line of its font high then, in whole px, and
/// a pixel (Chrome 160; Firefox 162 has no pixel more).
pub fn heightOfNone(tree: *const Tree, index: Index) f64 {
    const font = text_metrics.Font.of(tree.get(index).style);
    if (tree.get(index).style.fits_contents) return 0;
    return rowsOf(tree, index) * (font.wholeAscent() + font.wholeDescent() + 1);
}

fn rowsOf(tree: *const Tree, index: Index) f64 {
    return tree.naturals.get(index).?.height;
}
