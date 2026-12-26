# Architecture: A wall is asked about where everything passes, and what is nobody's meets every rule

**Date**: 2026-12-25
**Lesson**: A rule that keeps something in is asked about at the one place that everything passes on its way out, not by each of those who send something. Where the rule depends on who asks, whoever does not say who he is meets the strictest answer. The test has every way out that there is, each with a twin that may pass.

**Why**: Those who send are many and grow, and each has to remember the rule. One that forgets works perfectly: nothing fails, nothing is logged, and the only sign is a request on a server that nobody looks at. A wall with one gap has no use at all, for what wants to get out needs one.

**What Happened**: Crane's `--blockedUrlPattern` keeps an agent's browser away from an address. Its rules went with the page's session, and a request was held to them if it named its page. Fetches, pictures, frames and links did. A WebSocket's handshake is no request of Fetch's; a report of a policy violation and a service worker's script name no page; a download was given a copy of its page's settings in which the rules were left out. The option had been tested with fetches, and passed. Puppeteer's own tests asked for a WebSocket.

**Fix**:
1. One function answers for whatever is about to go to the network, the WebSocket's handshake too.
2. A request that names no page and no worker is held to every rule in force in its browser context, so a kind that is added next year without a thought is refused rather than let through.
3. The test makes fifty kinds of requests, each to the refused address and then in the same way to one that is allowed. The second says that the kind works and that the first has had its turn: no waiting for something not to happen, and no kind that asks for nothing and passes.
4. The client in the test says what the real one says, message by message, taken from its log. Mine enabled a domain first, out of habit; Puppeteer does not, and with it a popup still got through when all was green.

**Takeaway**: **For each option that keeps something in, name the function that everything passes on its way out. Then list the ways out from the code that makes requests, not from memory, and run the list with the option on.**
