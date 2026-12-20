# Performance: An open-addressed cache evicts by a rank unrelated to slot position

**Date**: 2026-12-20
**Lesson**: A bounded cache kept in a linear-probing table must choose its victim by a rank that does not depend on where entries sit in the table. Evicting the lowest full slot packs the table into one long run. A cursor over the slots avoids the packing but loses most hits on a cycle of keys longer than the cache. Evicting the entry with the smallest hash, kept in a min-heap, avoids both.

**Why**: Linear probing places each key at its home slot or at the first empty slot after it. Evicting the lowest full slot empties the low end of the table, so later inserts and probes pile up past it. On a stream of new keys the entries pack into one run, and every miss walks to the end of that run. A cursor that walks the slots evicts roughly in insertion order, which behaves like FIFO: on a cycle of N keys over a cache of fewer than N, every key is evicted shortly before it is asked for again. A rank fixed by the key alone, such as its hash, keeps the same subset of a cycle every pass, so that subset hits. It is also spread evenly over the slots, so it never packs the table.

**What Happened**: Lane match1 (GitHub #649) replaced the parsed-selector cache's std.StringHashMap with a 512-slot linear-probing table of up to 256 entries. It first evicted the lowest full slot, reading Blink's `entries_.erase(entries_.begin())` as "the first bucket". The Linux cost job then put query.qsa-sibling-general-large at 1.046 instructions and agent-by-test-id-large at 1.042. A Python model of the table, using the same hash, showed an average probe of 44 to 57 slots on a stream of 4,000 new texts. The cursor fix (5c5fe7a70) cut that to about 3, but agent-by-test-id rose 35% and qh-query-selector 16.5%. In the model, the cursor hit 0% of a 1,700-text stride where lowest-slot hit 14%, and 69% of a 300-text cycle where lowest-slot hit 84%. Smallest-hash eviction (2378af468) had a maximum probe of 25 and an average of 2.4, with the same hits as lowest-slot (13.8%, 83.7%). The re-measure put agent-by-test-id at 0.870 and every query row within the bar.

**Fix**:
1. Model the table before choosing a policy. A short script with the real hash runs three streams: all new keys (probe length), a cycle a little longer than the cache, and a long stride (hit rate).
2. Rank entries by something fixed per key, such as the hash, and keep the rank in a heap so each eviction costs O(log n).
3. Pin both properties in tests: a maximum probe on the all-new stream, and exact hit counts on the two cycles (cache.zig, "past its bound keeps the texts with the larger hashes").

**Takeaway**: **In an open-addressed cache, choose the eviction victim by a rank of the key, never by its slot: slot order either packs the table or turns into FIFO, which misses every key of a cycle longer than the cache.**
