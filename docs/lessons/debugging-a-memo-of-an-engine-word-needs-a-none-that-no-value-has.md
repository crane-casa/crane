# Debugging: A memo of an engine word needs a "none" that no value has

**Date**: 2026-12-23
**Lesson**: A memo that compares a raw word of the engine's - an argument, a receiver - with the one it saw last must not say "nothing seen yet" by a word that a value can have.

**Why**: With compressed pointers V8's small integer n is the word 2n, so the number 0 is the word 0; a heap object's address is odd. A
memo emptied to 0 agrees with a call that passes the number 0.

**What Happened**: `document.createElement(name)` keeps the last name's address and the tag it came to, and is emptied by each collection
(lane node650, GitHub #650). `document.createElement(0)`, the first call after one, compared 0 with 0 and took the tag it did not have. A Debug
build ended there: its check read the name's text, and a number has none. A release build made an element of tag 0 where the document had
prepared one, and only because tag 0 is `html`, whose elements are not prepared, did it answer what it should. Lane bind621 read it while it
gave `createElementNS()` the same memo (GitHub #926).

**Fix**: `ffi.LastCall.no_object`, the word 1: odd, so no small integer's, and lower than any object's address.

**Takeaway**: **Before a word of the engine's is a memo's key, write down which words a value can have there, and take the empty key from the
others. A test calls the member with 0, first and after a collection.**
