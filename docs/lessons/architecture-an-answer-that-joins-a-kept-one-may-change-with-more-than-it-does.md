# Architecture: An answer that joins a kept one may change with more than it does

**Date**: 2026-12-25
**Lesson**: A record of kept answers is good for as long as the inputs of its first answers stand. A new answer that reads something else needs its own look at when it is asked again.

**Why**: The memo has no key that says what it was made from. Whoever adds a field sees a function that is asked once and kept, and takes the reason for it to be true of the new field as well.

**What Happened**: `Contents.facts` (src/dom/style/sheet.zig) says of a sheet whether it has rules for `::before`, fonts, properties and the like. Each of these was read from the sheet's rules, which never change while the contents stand, so the answers were kept from the first question on. #1256 added three: which pseudo-elements the rules for a host, a slot and a part make. They are read from the buckets, and the buckets hold the rules whose `@media` conditions hold now: another width of the window files them again. The kept answer stayed the one of the first width. A component's `@media (max-width: 600px) { :host::before { content: "x" } }` made nothing when the window became narrow, and after a reload it did. No test made a window narrow with such a rule. It was found by the next change that added a fourth answer from the same buckets.

**Fix**: Ask again where the input is made again: `Contents.file` ends with it, when the answers had been asked before.

**Takeaway**: **Before you add a field to a kept record, name what the field is read from, and find who changes that.** The place that changes it is where the record is asked again, and a test there moves the input once in each direction.
