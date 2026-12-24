# Architecture: A signal that is narrowed for one listener's reason is lost to the others

**Date**: 2026-12-23
**Lesson**: "New data of a Text gives no element another style" was true, and the step that heard of it stopped hearing. The same step was the one that looked for the web fonts that texts need, and new characters need new faces.

**Why**: A notification has a sender and as many readers as its handler has uses. A reason to leave a case out is a reason for one of the uses. The handler's name ("style resources are looked for again") named two: the images that styles use, and the faces that texts use.

**What Happened**: A performance round made writing a text's data cheap by leaving it out of the generic children changed step, with the sentence above as its comment. From then on `text.data = 'Ж'` in a page that has its font in subsets by unicode-range fetched no face, until something else changed a child (GitHub #1010). No test failed, because the one test of that path inserted a text. It came out only when each way in which a text can come to need a face got a line of its own in a test.

**Fix**: The style invalidation, which hears of the data in any case, tells the fonts by their own name (resource_loading.State.textsChanged), and a page with no web font is asked one bit. A Debug build looks at every element after each selection and fails at a face that was not asked for.

**Takeaway**: **Before you leave a case out of a signal, list what its handler does for each of its readers, and give the reason for every one of them. A comment that names one reason for a handler with two uses is a bug report.**
