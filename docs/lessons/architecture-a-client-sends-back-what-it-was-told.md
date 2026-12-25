# Architecture: A client sends back what it was told

**Date**: 2026-12-25
**Lesson**: Where a protocol lets a client change something by sending the whole of it, the whole is what the client was told. Tell it all that is its to change, and add the rest yourself after its answer.

**Why**: `Fetch.continueRequest` takes `headers`, which "overrides the request headers". Playwright and Puppeteer add a header with what they were told and one more: `{ ...request.headers(), 'x-mine': '1' }`. So the list in `Fetch.requestPaused` is half of a round trip, and a name that is missing there is a header that the server never gets.

**What Happened**: Crane told the headers that the request had before its network step, three or four of them, and took the client's list for all that goes out (GitHub #1303, #1304). A route that added one header took away the cookies, `Origin`, `Referer` and `User-Agent`: whoever added a header was signed out. 20 of Playwright's own tests failed for it, and none of Crane's, which sent lists of their own making. Either half of the repair alone is wrong too: with more names told, the headers that Chrome tells nobody (`Cookie`, `Accept-Encoding`, `Sec-Fetch-*`) are still lost, and with everything that is missing put back, a client can take nothing away.

**Fix**: One place says whose each header is (src/fetch/algorithms/told_headers.zig): the request's own, which a client is told, may change and may leave out; and the network's, which are made after the client has answered, from the request as it is then. What is told at each event was asked of Chrome, name by name.

**Takeaway**: **Before a client is told of something that it may send back changed, divide its parts in two: those it is told, where what it leaves out is gone, and those it is not told, which you add after its answer. A part in neither list is lost, and nothing says so. Test with what clients send, which is what they were told.**
