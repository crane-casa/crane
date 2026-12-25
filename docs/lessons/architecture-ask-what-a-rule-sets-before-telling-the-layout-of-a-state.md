# Architecture: Ask what a rule sets before telling the layout of a state

**Date**: 2026-12-24
**Lesson**: A state that comes and goes all the time - `:hover`, `:focus`, `:active` - reaches the layout only through rules that set something a layout reads. Most such rules only paint, and the declarations say so without any style being made.

**Why**: Styles are made here when somebody reads them, so nobody knows what a new style is until then. To be safe, a state that a selector reads marked the style of the element as stale for the layout, and the next read of a place made that style again to find out that no box was another one. The user agent's own sheet has a rule for `:focus-visible` that sets an outline, so this was so for every page and every `focus()`.

**What Happened**: focus() began to bring its element into view (GitHub #1020), which reads places. It went from 82,000 instructions a call to 221,000, 27 % of them for the two styles that a focus moves, and one more for `scroll-margin`, which hardly any page sets. Making the comparison cheaper saved a tenth.

**Fix**: Two questions that are answered once for a sheet, not once for a call. The invalidation notes for each state whether a rule that reads it sets more than what is painted (`painted.zig`: a list of longhands that is checked against the ones a layout reads when Crane is compiled, and whose default is "it does"). And a sheet keeps whether any of its rules sets a scroll margin (`SheetRecord.maySetScrollSides`), so that nobody makes a style to learn that it is 0.

**Takeaway**: **Before you make something again to see whether it changed, ask whether what changed could have reached it: a property of the rules, asked once for a sheet, is cheaper than any comparison of what they produce.**
