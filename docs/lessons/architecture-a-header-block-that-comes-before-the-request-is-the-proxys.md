# Architecture: A header block that comes before the request is the proxy's

**Date**: 2026-12-25
**Lesson**: A library that speaks a protocol for you hands every message of a kind to one callback, also those that are not for you. "The first block that is no 1xx" is a guess at which one answers the request. What answers a request comes after the request has gone out, on the connection that it went out on: keep both, and ask them.

**Why**: To reach an https: site through an HTTP proxy, curl sends CONNECT first, and gives the proxy's answer to the header callback as it gives a response's. The callback took the first final block. That is right for every request but the first on each new connection, and those through a proxy alone, so no test and no run on a direct line saw it.

**What Happened**: A copy of nytimes.com was replayed through a local proxy, and Crane loaded a tenth of the page. 45 requests had failed with "net::ERR_FAILED", all of them the first on their connection. Behind any proxy the first response of an https site had the proxy's headers or none: no Set-Cookie, no Content-Security-Policy, no Access-Control-Allow-Origin (GitHub #1288). A proxy that refused was told to clients as the site's 403. One that asked for a password was asked for it again and again: the password went out in the request for the site, which never left.

**Fix**: `beforeEachRequest` notes the connection that the request goes out on, and a header block on any other connection is the tunnel's (curl_backend.zig `answersRequest`, `noteTunnelLine`). Nothing of it reaches the page but the question of a 407. `Proxy-Authorization` goes by CURLOPT_PROXYHEADER.

**Takeaway**: **Run the browser behind a proxy, one that says nothing, one with headers, one that asks for a password and one that refuses, whenever the network code changes. And when a replay behaves unlike the live page, ask why before you blame the replay: the tool that was meant to measure something else had found the worst bug of the week.**
