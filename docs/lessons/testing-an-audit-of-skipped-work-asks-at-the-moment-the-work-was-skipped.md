# Testing: An audit of skipped work asks at the moment the work was skipped

**Date**: 2026-12-22
**Lesson**: A Debug check that runs skipped work to prove it had nothing to do must run it where its turn was, not at the end: by then something else may have given it work.

**Why**: "This step has nothing to do here" is true at one moment. A dispatch that skips a step by a fact (this document has a style resource, this document has an iterator) reads the fact when the step's turn comes. An audit that calls the skipped steps after the whole dispatch reads what the later steps have changed since, and blames a skip that was right.

**What Happened**: Insertion, removal and children changed steps are chosen by facts of the document (GitHub #653), and a Debug build calls every step that was skipped and fails when one acts. The audit ran once, after the dispatch. When a style element's own children changed steps gave its document the first `url()`, the generic step for documents with style resources had already been skipped, rightly, and the audit found that it "acted". 21 web platform test files crashed in the bug-finding runner of a merge train, after every unit test of the lane had passed: none of those had a document whose fact changes inside one dispatch. The shipped build was right all along.

**Fix**: Each skipped step is asked in its turn, between the step before it and the step after it, with the arguments its turn had. The test for it registers two steps, one that has a filter and one after it that makes the fact true, and expects that the filtered one never acted; and a page's own case, the first `url()` of a document.

**Takeaway**: **A check may only judge a decision by what the decision could see. And a Debug audit is code that every Debug run executes: before the lane is READY, the bug-finding runner runs the directories the audit reaches, because the unit tests only have the cases you thought of.**
