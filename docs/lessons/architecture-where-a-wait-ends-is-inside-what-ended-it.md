# Architecture: Where a wait ends is inside what ended it

**Date**: 2026-12-25
**Lesson**: A function that hears "this wait may be over" is called from inside whatever ended the wait. Let it queue the next step, and give any work of its own to that step's task.

**Why**: A wait ends in many places: a fetch's completion, a removal, a cancellation that goes through a list of fetches. Each caller is in the middle of something and has pointers into it. Work that is added at the end of the wait runs in all of these places, and what it changes is what one of them is going through.

**What Happened**: A page's load event was to wait for the images and the fonts that its styles use (GitHub #1418): when nothing else holds the load back, the styles are made, what they use is asked for, and it is asked again whether anything holds the load. Gecko does this where its load group empties (nsDocLoader::DocLoaderIsEmpty), so the first version did it in Document's `queueLoadUnlessDelayed`, where a delay ends. In Crane that is called from an image's own fetch as it ends, and from `abortDocument` (src/dom/style/resource_loading.zig), which goes through the map of the document's images and cancels each: to make the styles there adds images to that very map. No test had met it. A look at who calls the function did.

**Fix**: `stylesHoldLoad` is asked at the end of the parser and in the load's own task, with nothing else on the stack. The task takes the load back when a fetch has begun, and the end of that fetch queues it anew, as for every other delay.

**Takeaway**: **Before you add work to a function that hears of an end, list its callers and ask what each is in the middle of. Give the work a task of its own, and let that task look again.**
