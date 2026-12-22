# Performance: A cheaper check that reads the same inputs costs the same

**Date**: 2026-12-20
**Lesson**: Removing a function from a profile does not save its cost if the code that replaces it still reads the same inputs. Price the replacement by the reads it makes, not by the function it removes.

**Why**: A per-read validity check usually costs what it takes to reach its inputs: the lookups, brand checks and calls. Hashing or comparing them is cheap. A design that drops the check but still pulls the same inputs moves the lookups somewhere else, and the instructions stay.

**What Happened**: Lane bst598 (GitHub #585, #598). A geometry read with nothing changed computed the layout revision on every read: layout_source.revision 241 instructions, Document.countsOf 59 and styleEngineOf 56, plus 169 in Layout.ensure. The lane predicted about 460 instructions saved per read from a renderer-side clean bit, which reads only `LayoutSource.pulledInputs`: the inputs no report names (the style engine's versions, the viewport, the host's emulated media).
- The two-point measurement at the tip saved 85 (layout.read-1000 micro 1,995 to 1,910).
- Branch stacks showed why. The pull reached the same inputs: pulledFrom 126, pulledInputs 58 and styleEngineOf 58 made 242 a read. That route goes Document to engine, defaultView, the Window's state twice and the navigables, each with its own brand checks.
- The revision's lookups had moved into the pull. Only ensure's map lookup was really gone (169 to 76).
- The same lane's first measurement had already disproved the issue's own cause: a mutex and a type-name search, 2% of a geometry read and 0.7% of a getComputedStyle.

**Fix**:
1. Before predicting a saving, list each input the replacement reads and price its route. A route that crosses objects (a Document, its Window, the tab) costs a brand-checked state lookup each time.
2. To really remove a check, have the writers push: a bit or a version the read tests in one load. What cannot be pushed (an iframe's viewport, which is its container's box in the parent's layout) stays pulled, and only for the documents that need it.
3. Measure the replacement two-point with branch stacks before the gates. The clean bit was right and cheap to keep; its saving was not the predicted one.

**Takeaway**: **A check's cost is the reads that reach its inputs. A replacement that pulls the same inputs pays the same reads. Price the replacement by its reads, and push the inputs to make it cheap.**
