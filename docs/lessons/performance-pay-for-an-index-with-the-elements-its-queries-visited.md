# Performance: Pay for an index with the elements its queries visited, not with the number of asks

**Date**: 2026-12-22
**Lesson**: A structure that is made on demand and dropped on change should be made once the work done without it equals the work of making it. Counting asks ("the second query makes it") says nothing about what those asks cost.

**Why**: This is the ski-rental problem: rent (walk) or buy (make the list) without knowing how many more queries come before the next change. Buying when the rent paid reaches the price costs at most twice the best choice in hindsight, and no deterministic rule has a better bound. A rule that counts asks has no bound at all, because one ask may have visited a dozen elements and another the whole document.

**What Happened**: The document's query index made a class's list at the second ask of one tree version (lane qperf1). `querySelector('.card')` on a page of 54,000 elements visits a dozen elements and stops. A script that changed the page and then asked it twice made a list of every card each time: about 3,000,000 instructions a query where the walk costs 4,000 (GitHub #743). No row of the suite read it: every query row asks the same page again and again without a change.

**Fix**: Each query adds the elements it visited to every list it asked for that is not made; a list is made when its sum reaches the document's node count. Two refinements were needed for the bound of two to hold: (1) one visit pays for one making only (`Index.credit`), or a walk for `.a.b` would pay for two; (2) a query that reads another list pays for the elements it read there, as a walk does. And when the query that completes the payment walks the whole document anyway, it collects the list as it goes, so the making costs no walk.

**Takeaway**: **Decide "make it now?" by work done, not by asks, and prove the bound with a test that counts elements visited, on a page that changes between queries and on queries that end early.** Rows that never change the page cannot see the mistake.
