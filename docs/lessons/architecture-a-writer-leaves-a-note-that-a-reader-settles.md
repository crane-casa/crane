# Architecture: A writer leaves a note that a reader settles

**Date**: 2026-12-24
**Lesson**: Work that only some pages ever see is noted when its cause comes, and done by the first reader; the test counts the work of a page that has no reader.

**Why**: A text area scrolls after each letter so that its caret is in view, and where the caret is only the layout of its text can say. A letter is one of the hottest things that a client does, and most pages never ask where a field is scrolled to.

**What Happened**: The first design laid the text out at each letter. The ruling was that a page that never measures or scrolls a text area pays nothing (GitHub #1067). The letter now leaves a note with the Browser (src/html/field_caret.zig `moved`), and whoever asks where the field is scrolled to settles it first (`settle`). A page may also hear of the scroll without asking, by a listener: so the writer asks one more question, whether a listener could hear it. "Any listener for scroll" would have been the wrong question, since most pages listen to their window's scroll and the event of an element does not bubble: only a listener of the field itself and those that capture on its way count.

**Fix**: Three parts: a note that costs a pointer; one place where every read settles it; and an exact list of who would hear without reading. A test types a thousand letters into a page with a bubbling scroll listener on its window and asks the layout how many texts it has laid out: none (tests/html/str652_text_area_test.zig).

**Takeaway**: **Ask who would notice if the work were not done now: when only a reader would, leave a note and let him do it, and count the work of a page without one.**
