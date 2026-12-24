# Architecture: What was noted is looked at in a world that has moved

**Date**: 2026-12-23
**Lesson**: A change was noted while its document was shown, and looked at when the task ended. In between the same task had removed the document's frame, so the look answered for a document that no update comes to any more.

**Why**: To note now and look later is a queue, even where it is one bit and one list that the end of the task empties. Everything that was true when the entry was made can have ended by the time it is read: the document is inactive, its navigable is gone, its page is cached. The code that made the entry asked for those things. The code that reads it must ask again.

**What Happened**: #59 notes the first change of a document that somebody waits in, and asks at the end of the task whether an update of the rendering has anything to do. A page changed something in an iframe and removed the iframe in the same task. The look found the document, found that its focused element was no focusable area, and a Debug check failed: "the end of a focusable area was not seen by the element's owner". The end had been seen. The document was shown nowhere, so no update would ever have run its focus fixup. Three pages of a batch's joined tree crashed the checked build; the lane's own pages all kept their frames until the next task.

**Fix**: The look asks first where the document is shown (`rendering.whereShown`: is it the active document of its navigable), as the update itself does when it gathers its documents. One that is shown nowhere is left out, and stays watched for when its page comes back.

**Takeaway**: **Whoever empties a list of noted things asks each of them first what its writer asked, with the very function that the real work uses to choose. And give each such list one test in which the thing goes away between the note and the look.**
