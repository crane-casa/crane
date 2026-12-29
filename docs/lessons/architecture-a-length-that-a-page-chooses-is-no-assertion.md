# Architecture: A length that a page chooses is no assertion

**Date**: 2026-12-27
**Lesson**: "No message is longer than 256 MB" was true of every message that somebody had in mind, and a page made one that was.

**Why**: An assertion says that the program's own steps cannot do it. A length that comes from a script, a client or a server is no step of the program's: it is input, however many of our own functions have passed it on. Where the check stands in the process that all pages share, it ends all of them.

**What Happened**: With a process for each page (GitHub #691) the two ends speak in messages, and the browser's end asserted that what it says fits. It says what pages say, with a few words of its own beside it. A page that fetched through its service worker with a header of 268,435,221 letters said a message that just fitted; the browser's, for the process of the worker, was 60 bytes longer, and the browser was gone with every page in it. Four registrations with scopes of 100 MB did it too: each was short enough, and the list of them was not.

It was found by asking, for each kind of message, who gives each part its length, and by trying the lengths around the limit one by one (a search between a length that works and one that ends the page: 12 tries).

**Fix**: The sender looks at the length before it says anything. In a page's process what is too long is an error of the call that asked for it (a network error, `messageerror`, a refused answer). In the browser's process it is the end of the channel to that one page, and never of the program. A page may say a little less than the browser may, so what is passed on has room for what is added.

**Takeaway**: **Before you assert a length, name who chooses it. If it is not the program, it needs an answer.**
