# Spec Compliance: "The same object each time" is said of one holder

**Date**: 2026-12-22
**Lesson**: Where a standard says that the same object must be returned each time, find out of which object it says this, and keep the record there. On something that several of those holders share, the record hands one holder's object to another.

**Why**: HTML 6.11.3.1 has the same DataTransferItem returned "each time a particular item is obtained from this DataTransferItemList object". The item itself is in the drag data store, so the store looked like the place to note which object stands for it. But every event of a drag has a DataTransfer, and so a list, of its own for the operation's one store, and the event's end ends what its objects can read (6.11.4, the last step).

**What Happened**: Lane parse2 (GitHub #871): a page that looked at `items[0]` in dragover, as drop zones do to show that they take a file, was given null for the file in its drop listener. The object made in the first event was handed out in every later one. The item list's own tests each had one DataTransfer that script made, so none of them could see it. It was found by a test for another member, which asked the item for its kind in every event of one drag, to be sure that the test asked something.

**Fix**:
1. The list keeps the record, weak, beside the edge that keeps the object: one object for an item within an event, another in the next. The store knows no wrapper.
2. The tests drag for real, with a pointer, and look at the item in each event: its object is new, is the same when asked again, and the earlier ones say nothing any more; a file added in dragstart is there in drop; an item removed is in no later event.

**Takeaway**: **Test an identity with two holders of the shared thing, one after the other. Kept in the wrong place, it passes every test that has one.**
