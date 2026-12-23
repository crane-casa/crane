# Performance: Ask every call in a small page and in a large one

**Date**: 2026-12-22
**Lesson**: Count each DOM call in two sizes of page, the first time it is asked and after an unrelated change, beside the browser: a call that grows with the page is what a user feels, and no loop over it in a small page shows it.

**Why**: A loop over one call says what the call costs, not what it depends on. Where an answer is kept, the loop counts the second use and every one after it. What a page does is the first use, once for each of its own objects.

**What Happened**: GitHub #621 had counted 150 calls one at a time and called a form's member reads done, at the browser's figure. Another lane then met a page of 1,700 forms among 53,728 elements: the first read of each form walked the document, 2.9 seconds where Chrome 160 takes 3 ms (GitHub #798).

**Fix**: A survey of 150 calls, each run 40 times in a page of 1,000 and of 20,000 other elements with a class and a text changed before each run. It took ten minutes to write and found ten more calls that grew with the page: checkValidity() 3 ms, requestSubmit() 2.8 ms, `customElements.define()` 1.1 ms for a name no element has, `input.labels`, reset(), a FormData, a radio button. Their tests compare the instructions of the two sizes with each other, so no number in them ages.

**Takeaway**: **Before a call that finds something in the tree is called done, count it in a page ten times as large, the first time and after a change.**
