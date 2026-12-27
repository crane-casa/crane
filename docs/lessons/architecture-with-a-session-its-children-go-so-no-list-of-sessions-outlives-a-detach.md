# Architecture: With a session its children go, so no list of sessions outlives a detach

**Date**: 2026-12-26
**Lesson**: To end several things of a tree, look for the next one after each that has ended. A list that was made before can have both a thing and one of its descendants.

**Why**: `Server.detach` ends a session and every session that was attached over it. A client builds that tree as it likes: a page attached by a service worker's session, and the same worker attached by that page's. Two sessions that look like brothers, both of the kind that is to go, are then the one below the other.

**What Happened**: As a page commits a document of another origin, its sessions let go of the last origin's service workers. That place alone made a list of changes and then went through it, and random valid commands of several clients brought a list with a session and its grandchild (GitHub #1853). Every other place in the server looked afresh already, two of them after the same mistake (`disposeRenderer`, lane cdpr's G12). Chromium made it too, and says so in `TargetHandler::SetAttachedTargetsOfType`.

**Fix**:
1. What is to go is found by a question that is asked again after each one: `while (for (sessions) |s| { if (sessionOnLeftWorker(s, page)) break s; } else null) |s| self.detach(s, true);`.
2. What is to come is attached after that, in a walk by the index: an attach appends, and takes nothing away.
3. All loops of the server over sessions, targets and contexts were read for it.

**Takeaway**: **Where one end brings others, ask "which is next" after each end, and never write down who is to go.**
