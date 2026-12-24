# Performance: Ask every call in a small page and in a large one

**Date**: 2026-12-22
**Lesson**: Count each DOM call in two sizes of page, the first time it is asked and after an unrelated change, beside the browser: a call that grows with the page is what a user feels, and no loop over it in a small page shows it.

**Why**: A loop over one call says what the call costs, not what it depends on. Where an answer is kept, the loop counts the second use and every one after it. What a page does is the first use, once for each of its own objects.

**What Happened**: GitHub #621 had counted 150 calls one at a time and called a form's member reads done, at the browser's figure. Another lane then met a page of 1,700 forms among 53,728 elements: the first read of each form walked the document, 2.9 seconds where Chrome 160 takes 3 ms (GitHub #798).

**Fix**: A survey of 150 calls, each run 40 times in a page of 1,000 and of 20,000 other elements with a class and a text changed before each run. It took ten minutes to write and found ten more calls that grew with the page: checkValidity() 3 ms, requestSubmit() 2.8 ms, `customElements.define()` 1.1 ms for a name no element has, `input.labels`, reset(), a FormData, a radio button. Their tests compare the instructions of the two sizes with each other, so no number in them ages.

**Status** (2026-12-24, lane sel667, GitHub #1112): not enough for an answer that is kept. A live list - `getElementsByClassName('row')` - was at the browser's figure in every row that read it, of a page that stood still, and after a class or an element had changed, for which Chrome walks the page again too. What no row had was a change that the list does not depend on: a page goes over the list and sets an attribute, a style or a text of each element, and Crane walked the 2,200 elements of the page once an element, 109,000 instructions where Chrome 160 takes 2,400. So a kept answer is counted three times: read again with nothing changed, after a change that it depends on, and after one that it does not. And the change has to be one: the first page written for this set each attribute to the value that it had, which changes nothing, and showed nothing.

**Takeaway**: **Before a call that finds something in the tree is called done, count it in a page ten times as large, the first time, after a change that its answer depends on, and after one that it does not.**
