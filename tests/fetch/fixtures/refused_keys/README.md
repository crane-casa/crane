# Two certificates whose keys are on Chrome's list of refused keys

Public certificates, unchanged from Chromium's `net/data/ssl/blocklist/` (main
branch, `c80ad2f090de`, December 26, 2026), which has one for nearly every key of
`net/cert/cert_verify_proc_blocklist.inc` and, in its README.md, the reason for
each. Both are roots that people were asked to install by hand or that a system
once trusted, and both have signed themselves with a hash that is still accepted,
so that nothing but the list stands against them.

| File | Chromium's name | Subject | Key | Valid until |
|---|---|---|---|---|
| qaznet-root.pem | `00309c736dd6...pem` | C=KZ, CN=Qaznet Trust Network | RSA | February 2, 2046 |
| wosign-ecc-root.pem | `8b45da1c06f7...pem` | C=CN, O=WoSign CA Limited, CN=CA WoSign ECC Root | P-384 | November 8, 2044 |

tests/fetch/img171_refused_keys_test.zig gives each to kit/curl's verifier as the
certificate that the user's own settings trust and as the server's own. No key of
theirs is here, and nothing is signed with one.
