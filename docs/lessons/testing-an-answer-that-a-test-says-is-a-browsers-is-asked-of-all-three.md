# Testing: An Answer That a Test Says Is a Browser's Is Asked of All Three

**Date**: 2026-12-26
**Lesson**: Where a test's header says that its answers are a browser's, a script puts every one of its cases to Chrome, Firefox and Safari, and the count goes into the header.

**Why**: Such a sentence is written once, for the cases that were there that day. Cases that come later stand under it unasked, and the test then holds Crane to a mistake in a browser's name. One browser alone also cannot say whether its answer is the web's or its own.

**What Happened**: Three files of tests for SVG pictures said "the answers here are Chrome 160's" (GitHub #1566, #1574, #1575). One case gave the rule `.a > .b` to an element that stands in no `.a`, because Crane's new reader did so, and the test agreed with the reader. Then the drawings of the three files were put to Chrome 159, Firefox 161 and Safari 27.3. The three agreed on nearly all, 388 of the 396 that there are now, and on this one against Crane. The first repair left such rules out, and said that the library's own reader had done the same. It had not: it gives a rule to every class that a selector names. A drawing of W3C's own tests showed it, six green shapes before the batch and two after the repair: the tests' own cases had been asked for, and a change of a reader has to be put to real files as well, before and after. Eight drawings have more than one answer. In five of them one browser stands alone, twice Firefox and three times Safari, and Crane is with the other two; in two Chrome is alone and Crane with it, for 3,000 groups in each other; and one goes by the reader's dark setting.

**Fix**:

1. Write the cases as a table, so that a script can lift them out of the test and make a page of them.
2. Ask all three on one Mac, none with a window: Chrome with `--headless=new`, Firefox with `--headless`, each with a profile of its own that is deleted after it, and Safari's engine by a `WKWebView` in a process of `osascript -l JavaScript`. The page posts its answers to a server on the same machine. 396 drawings take a minute.
3. Count four things: where the three agree, where Crane differs from all three, and where one of them stands alone. The second is a bug.
4. Where they differ, the case's line says who does what.

**Takeaway**: **"The answers are Chrome's" is a claim about every line below it. Let a script ask, and ask all three.**
