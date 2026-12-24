# Workflow: A list of what is mine is not a check of who uses it

**Date**: 2026-12-23
**Lesson**: Remove a mirror on a pool host with `crane-pool.sh drop <mirror>`, never with `rm -rf` over ssh. `drop` asks the host's build slots who is in the directory, and refuses when somebody is.

**Why**: A name in a clean-up list says who made the directory once. Mirrors are found by name, so anybody can build in one again, and a mirror that was kept for its warm cache is the one that will be built in again.

**What Happened**: Lane rel805 had built arm64 trees in `train-armhtml` in the morning and wrote the name into its list of things to remove. At noon the integrator started the early arm64 gate of a merge batch in that same mirror. At 1:17 PM ET the lane worked through its list and removed the directory with `rm -rf`, half an hour into the gate. The next command was `crane-pool.sh drop` for the same name, and it answered at once: "in use: build slot 8 held by pid 150972".

**Fix**: The gate had to be started again; its build cache lay elsewhere and was whole. The lane's handoff now names `crane-pool.sh drop` and only mirrors that carry the lane's name.

**Takeaway**: **Before you delete something shared, ask the thing itself who is using it. Your own notes cannot know.**
