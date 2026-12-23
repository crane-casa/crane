# Debugging: A call that costs more each time may be paid at its objects' end

**Date**: 2026-12-23
**Lesson**: A count of instructions per call holds everything the process does for that call, the end of what it made too. Before you read a constructor that "grows", split the count by function, and count what is made and kept, made and dropped, and ended apart.

**Why**: The usual way to count a call is two runs of a page, with n1 and n2 calls, and the difference divided. Each run includes the page's end, where every object is torn down. A list that is searched when one of its members goes is quadratic there, and the division spreads it over the calls as if each had cost it.

**What Happened**: `new MessageChannel()` read 160,000 instructions between 2,000 and 12,000 channels and 541,000 between 12,000 and 40,000 (GitHub #892), kept and dropped alike. The constructor is the same few steps whatever the number. Its ports are on their realm's list, and `ContextData.forgetObject` searched that list from the first entry for each port that went: 28% of the instructions at 2,500 channels, nearly all of them at 40,000. The same list holds a page's fetches, sockets and workers. In the same afternoon the issue beside it (#891) turned out to be half as broad as the fault: a target's listeners were gone over for every `addEventListener()`, as reported, and for every event as well, at which 1,000 types cost seven times what they cost in Chrome. And Chrome, thought constant, is linear in the reported half.

**Fix**: A list whose members leave in any order has a way to a member's place: a link in the member (dom.live_range_list), or from some size on an index beside the list (infra.AddressPlaces, event_listener_list's `Index`). A short list has neither, and pays for neither.

**Takeaway**: **When a call's cost grows with the number made, look at the objects' end first: split by function at two sizes, and the function that grows says where. Then count the neighbours of the reported call on the same data, and the browser at the same sizes, before you design: the fault is the data structure's, not the call's.**
