# Testing: a page that a host call loads is there only behind the call

**Date**: 2026-12-27
**Lesson**: `Context.loadHTML` inside a `BrowserHost.call` returns before the page is there. Wait until `location.href` is the page's address before the test gives the page anything.

**Why**: A host's call is a task of the Browser's loop. A load that is asked for from inside a task only begins the navigation, and the navigation's own tasks run behind that one (`Context.loadByNavigating`: `if (loop.in_run_once) return`). The next call is one more task. Where the Browser's thread gets a processor at once, the new page is there by then. Where it has to wait for one, the call comes first, and its script runs in the initial about:blank page. That page is then left, and what the script made ends with it: its variables, its listeners, its workers.

**What Happened**: GitHub #1636. "every worker's last request comes from two Browsers at once" waited for sixteen requests and got eight, once in the verify of a batch, on a host with a load of 70 to 90. It looked as if a worker's last request could be lost. Nothing had been left waiting: no request, no worker, no connection. What told the cause was to ask the page itself: it did not know the variable that the same page had set ("ReferenceError: ran is not defined"), so it was another page. It was always the second Browser, because the first one has the start of the second as time to get its page.

**Fix**: `open` waits with the helper that the file had already, `untilSays(i, "location.href", page_url)`. Every other test that loads in a host call has such a wait (`openPageWith` in tests/html/conc1_profile_blobs_test.zig).

**Takeaway**: **When something that a page made is gone without a trace, ask first whether it is still the same page. A load in a host call is a beginning: the page is there when it says its own address.**
