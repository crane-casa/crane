# Testing: Let the libraries that pages use say whether an input came right

**Date**: 2026-12-24
**Lesson**: An input is right when what listens to it comes to the same state as in the browsers; run the real editor from its own package and compare what it says of itself.

**Why**: A click in a rich text is heard by a library that reads the caret back, asks where the press was, moves the selection itself and answers `beforeinput`. The page's own selection after the click says nothing of that.

**What Happened**: The rows of a probe say where Chrome and Firefox put a caret, and they differ in small things: which of two texts a caret between them is in, where a third press ends, whether `selectstart` comes. It was not clear which of those anything depends on (GitHub #1143). Quill, ProseMirror and Lexical run from their npm packages without a bundler (an import map, 320 KB packed). Fifteen steps each, clicks and letters and drags, and after each the editor's own words for its document and its selection: Chrome and Firefox came to the same 45 lines although their selections differ. So there is one right answer to meet, and what the two browsers do differently is ours to choose.

**Fix**: Three things make it a test: the packages with their versions and licences beside it, a function on each page that says the library's state in its own terms, and steps that wait for that line and not for a time.

**Takeaway**: **Where browsers differ in the small, ask who depends on it: if the libraries come to one state in all of them, that state is the specification.**
