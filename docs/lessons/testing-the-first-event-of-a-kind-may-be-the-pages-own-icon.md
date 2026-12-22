# Testing: The first event of a kind may be the page's own icon's

**Date**: 2026-12-22
**Lesson**: A page asks for its default /favicon.ico when it is first idle, so its request, its response and its log entry come whenever that moment comes: before your own request's, after, or in between. A test that takes "the first Log.entryAdded" or "the next Network event" for its own request's holds until a host is slow enough.

**Why**: The default icon is fetched at the first idle point after load, as in Chrome, not at a fixed place in the order of requests. A fixture that waits for the load has not waited for the icon.

**What Happened**: Lane str652 (GitHub #706) asserted that the first log entry after a blocked request was the next request's 404. It passed on one run of the directory and failed three times of three on the next: the test server answers 404 to the icon as well, and that was logged first.

**Fix**: read events until the one whose URL or requestId is yours (cdp_client's waitNetworkEventFor, requestIdFor), and assert what must not come on the way. Never count events of a kind the page makes by itself.

**Takeaway**: **Name the request an event must belong to; "first" is only true on a page that asks for nothing by itself, and every page asks for its icon.**
