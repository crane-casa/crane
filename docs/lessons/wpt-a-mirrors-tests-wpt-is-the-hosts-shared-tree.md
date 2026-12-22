# WPT: A mirror's tests/wpt is the host's shared tree - a private server's files go outside it

**Date**: 2026-12-21
**Lesson**: On a pool host a mirror's tests/wpt is a symlink to the one WPT tree that host serves. Anything written "in your mirror" under tests/wpt is written for every lane. Give a private server a real copy of the tree and a config file of its own path, and check that the copy is a copy.

**Why**: crane-remote links the tree so that each mirror does not carry 1.1 GB. `cp -al link copy` copies the link, not what it points at, and every later command on `copy` then works on the shared tree without an error.

**What Happened**: GH #737's probe needed a server with a patched stash.py on ports of its own. Its script made the copy with `cp -al` on the mirror's tests/wpt, and so changed the shared tree on one host:
- config.json got ports 28000 and up. An hour later a WPT A/B started a fresh server, which came up on those ports, and its window ended at once.
- The patched stash.py stayed. It read settings from environment variables only the probe set, so the next server answered 500 to every stash request. Putting config.json back did not show this; one request to a stash handler did.
- Three probe pages stayed under fetch/api/abort.

**Fix**:
1. Copy what the link points at (`cp -a "$(readlink -f tests/wpt)" copy`), with no hard links, and stop unless `readlink -f copy` is `copy`.
2. Start it with `wpt serve --config <a path of your own>`.
3. To clean up a tree others use, compare checksums with another host's tree, then ask the running server for something that goes through each file you changed. A server keeps the module it loaded.

**Takeaway**: **Before writing under a path in a mirror, resolve it: if it leaves the mirror, it is everybody's.**
