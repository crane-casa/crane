# Architecture: A Memo of a Table's Ids Holds No Reference, So the Table Confirms Each Use

**Date**: 2026-12-22
**Lesson**: Code that remembers the ids it got from a reference-counted table, to skip the look-up the next time, asks the table for "one more reference if this is still that record"; it never takes the reference on its own word.

**Why**: An id is a place in the table. When the last reference to its record goes, the place is given to the next record that needs one. A memo that holds no reference does not keep its record alive, and outside Debug an id does not say whose generation it is, so a remembered id can name another text.

**What Happened**: A parser's list asks for the same attribute names and values row after row, so it kept the last eight ids of each (dom.element_attributes.ScannedIds) and took a reference with `retain(id)` when the bytes matched. The first version argued that the ids stayed good because the list's own elements held them. Two cases broke the argument, and neither is rare enough to leave: an allocation that fails half way through an element's attributes gives back the ones it had taken; and under a header's Content Security Policy an element's `nonce` is hidden once the parser inserts it, while the same parse goes on making elements with that nonce. In both the record could be gone, and the next `retain` would have counted on somebody else's.

**Fix**:

1. The table gets one function, `retainIf(scope, id, bytes) bool`: true, and a reference taken, only when the record at `id` is held by somebody and is that of `bytes` (attribute_names, attribute_values). It costs a compare of the text, which the look-up it saves would do too.
2. The memo asks it and falls back to `intern`. It needs no argument about who else holds the record.
3. A record that nobody holds but the table keeps for a while (a parked value) is not "held": only `intern` may take it out of where it waits.
4. One test for each way out: fail every allocation in turn and compare the counts; hide the nonce in the middle of the list, pass 300 other values through the table, and read the value again.

**Takeaway**: **A remembered id is a guess until the table that owns it has confirmed it: give the table the question, instead of proving at the memo who must still hold the record.**
