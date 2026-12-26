# Testing: A rare split is shown by forcing it in one place

**Date**: 2026-12-26
**Lesson**: When a test fails now and then and you think that bytes came in two parts, force the parts at one chosen place, say beforehand which test fails, in which case and with which words, and only then name the cause.

**Why**: A server on the loopback takes what the socket gives it. The head of a request almost always comes whole there, so what the server does between two parts of a head never runs, until a busy host splits one.

**What Happened**: The server of tests/fetch/refused_upload_server.zig gave each new stream the state "to be answered", and the right one when its head had come whole. When a head came in two reads it answered in between, before it knew what was asked. One of six new tests failed 2 of 15 times in verify mode on macOS, where it had passed 15 of 15 an hour before.

Three experiments followed, each with a forecast. Every read cut into 5 bytes: all six tests failed, but with other words. Cut into 700 bytes: none failed, since a head mostly begins a TLS record and fits. Only then came the one that counts: one head of twenty cut, in the one case that had failed. The same test failed, alone, in the same case and with the same error, three times out of three.

**Fix**: A stream begins as `arriving`, which nobody answers, and the end of its head gives it its state. With every read cut into 5 bytes all the tests pass now.

**Takeaway**: **A new record's first state is "not known yet", never one that acts. And a cause is shown when forcing it in one place brings back the same test, the same case and the same words; an experiment that only breaks more has not shown it.**
