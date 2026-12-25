
# Modern Algorithms in the Web Cryptography API

[Draft Community Group
Report](https://www.w3.org/standards/types#reports) 21 December 2026

Latest editor\'s draft:
: <https://wicg.github.io/webcrypto-modern-algos/>

Editors:
: [Daniel Huigens](mailto:daniel.huigens@proton.ch) ([Proton AG](https://proton.me/))
: [Filip Skokan](mailto:panva.ip@gmail.com) ([Okta](https://www.okta.com/))

Feedback:
: [GitHub
 WICG/webcrypto-modern-algos](https://github.com/WICG/webcrypto-modern-algos/)
 ([pull
 requests](https://github.com/WICG/webcrypto-modern-algos/pulls/),
 [new
 issue](https://github.com/WICG/webcrypto-modern-algos/issues/new/choose),
 [open
 issues](https://github.com/WICG/webcrypto-modern-algos/issues/))

[Copyright](https://www.w3.org/policies/#copyright) © 2026 the
Contributors to the Modern Algorithms in the Web Cryptography API
Specification, published by the [Web Platform Incubator Community
Group](https://www.w3.org/groups/cg/wicg) under the [W3C Community
Contributor License Agreement
(CLA)](https://www.w3.org/community/about/agreements/cla/). A
human-readable
[summary](https://www.w3.org/community/about/agreements/cla-deed/) is
available.

------------------------------------------------------------------------

## Abstract

This specification defines a number of post-quantum secure and modern
cryptographic algorithms for the [Web Cryptography
API](#bib-webcrypto "Web Cryptography API Level 2"), namely ML-KEM, Hybrid KEMs, ML-DSA, SLH-DSA,
AES-OCB, ChaCha20-Poly1305, SHA-3, cSHAKE, TurboSHAKE, KangarooTwelve,
KMAC, and Argon2.

## Status of This Document

This specification was published by the [Web Platform Incubator
Community Group](https://www.w3.org/groups/cg/wicg). It is not a W3C
Standard nor is it on the W3C Standards Track. Please note that under
the [W3C Community Contributor License Agreement
(CLA)](https://www.w3.org/community/about/agreements/cla/) there is a
limited opt-out and other conditions apply. Learn more about [W3C
Community and Business Groups](https://www.w3.org/community/).

This is an unofficial proposal.

[GitHub Issues](https://github.com/WICG/webcrypto-modern-algos/issues/)
are preferred for discussion of this specification.

## Table of Contents

1. [Abstract](#abstract)
2. [Status of This Document](#sotd)
3. [1. Introduction](#introduction)
4. [2. Specification Conventions](#specification-conventions)
 1. [2.1 Keccak bit strings](#keccak-bit-strings)
5. [3. Partial SubtleCrypto
 interface](#partial-subtlecrypto-interface)
 1. [3.1 Data Types](#subtlecrypto-interface-datatypes)
 1. [3.1.1 Key
 Formats](#subtlecrypto-interface-keyformat)
 2. [3.1.2 Key
 Usages](#subtlecrypto-interface-keyusage)
 2. [3.2 Methods and
 Parameters](#partial-subtlecrypto-interface-methods)
 1. [3.2.1 The encapsulateKey
 method](#SubtleCrypto-method-encapsulateKey)
 2. [3.2.2 The encapsulateBits
 method](#SubtleCrypto-method-encapsulateBits)
 3. [3.2.3 The decapsulateKey
 method](#SubtleCrypto-method-decapsulateKey)
 4. [3.2.4 The decapsulateBits
 method](#SubtleCrypto-method-decapsulateBits)
 5. [3.2.5 The getPublicKey
 method](#SubtleCrypto-method-getPublicKey)
 6. [3.2.6 The supports
 method](#SubtleCrypto-method-supports)
 3. [3.3 Checking support for an
 algorithm](#partial-subtlecrypto-interface-checking-support-for-algorithm)
6. [4. Encapsulation dictionaries](#encapsulation)
7. [5. Partial JsonWebKey
 dictionary](#partial-JsonWebKey-dictionary)
8. [6. ML-KEM](#ml-kem)
 1. [6.1 Description](#ml-kem-description)
 2. [6.2 Registration](#ml-kem-registration)
 3. [6.3 JSON Web Key Representation](#ml-kem-jwk)
 4. [6.4 Operations](#ml-kem-operations)
 1. [6.4.1
 Encapsulate](#ml-kem-operations-encapsulate)
 2. [6.4.2
 Decapsulate](#ml-kem-operations-decapsulate)
 3. [6.4.3 Get shared key
 length](#ml-kem-operations-get-shared-key-length)
 4. [6.4.4 Generate
 Key](#ml-kem-operations-generate-key)
 5. [6.4.5 Import Key](#ml-kem-operations-import-key)
 6. [6.4.6 Export Key](#ml-kem-operations-export-key)
9. [7. Hybrid KEMs](#hybrid-kems)
 1. [7.1 Description](#hybrid-kems-description)
 2. [7.2 Registration](#hybrid-kems-registration)
 3. [7.3 JSON Web Key Representation](#hybrid-kems-jwk)
 4. [7.4 Operations](#hybrid-kems-operations)
 1. [7.4.1
 Encapsulate](#hybrid-kems-operations-encapsulate)
 2. [7.4.2
 Decapsulate](#hybrid-kems-operations-decapsulate)
 3. [7.4.3 Get shared key
 length](#hybrid-kems-operations-get-shared-key-length)
 4. [7.4.4 Generate
 Key](#hybrid-kems-operations-generate-key)
 5. [7.4.5 Import
 Key](#hybrid-kems-operations-import-key)
 6. [7.4.6 Export
 Key](#hybrid-kems-operations-export-key)
10. [8. ML-DSA](#ml-dsa)
 1. [8.1 Description](#ml-dsa-description)
 2. [8.2 Registration](#ml-dsa-registration)
 3. [8.3 [`ContextParams`]{idl="dictionary"
 }
 dictionary](#context-params)
 4. [8.4 Operations](#ml-dsa-operations)
 1. [8.4.1 Sign](#ml-dsa-operations-sign)
 2. [8.4.2 Verify](#ml-dsa-operations-verify)
 3. [8.4.3 Generate
 Key](#ml-dsa-operations-generate-key)
 4. [8.4.4 Import Key](#ml-dsa-operations-import-key)
 5. [8.4.5 Export Key](#ml-dsa-operations-export-key)
11. [9. SLH-DSA](#slh-dsa)
 1. [9.1 Description](#slh-dsa-description)
 2. [9.2 Registration](#slh-dsa-registration)
 3. [9.3 JSON Web Key Representation](#slh-dsa-jwk)
 4. [9.4 Operations](#slh-dsa-operations)
 1. [9.4.1 Sign](#slh-dsa-operations-sign)
 2. [9.4.2 Verify](#slh-dsa-operations-verify)
 3. [9.4.3 Generate
 Key](#slh-dsa-operations-generate-key)
 4. [9.4.4 Import Key](#slh-dsa-operations-import-key)
 5. [9.4.5 Export Key](#slh-dsa-operations-export-key)
12. [10. AES-OCB](#aes-ocb)
 1. [10.1 Description](#aes-ocb-description)
 2. [10.2 Registration](#aes-ocb-registration)
 3. [10.3 [`AeadParams`]{idl="dictionary"
 }
 dictionary](#aead-params)
 4. [10.4 Operations](#aes-ocb-operations)
 1. [10.4.1 Encrypt](#aes-ocb-operations-encrypt)
 2. [10.4.2 Decrypt](#aes-ocb-operations-decrypt)
 3. [10.4.3 Generate
 Key](#aes-ocb-operations-generate-key)
 4. [10.4.4 Import
 Key](#aes-ocb-operations-import-key)
 5. [10.4.5 Export
 Key](#aes-ocb-operations-export-key)
 6. [10.4.6 Get key
 length](#aes-ocb-operations-get-key-length)
13. [11. ChaCha20-Poly1305](#chacha20-poly1305)
 1. [11.1 Description](#chacha20-poly1305-description)
 2. [11.2 Registration](#chacha20-poly1305-registration)
 3. [11.3 Operations](#chacha20-poly1305-operations)
 1. [11.3.1
 Encrypt](#chacha20-poly1305-operations-encrypt)
 2. [11.3.2
 Decrypt](#chacha20-poly1305-operations-decrypt)
 3. [11.3.3 Generate
 Key](#chacha20-poly1305-operations-generate-key)
 4. [11.3.4 Import
 Key](#chacha20-poly1305-operations-import-key)
 5. [11.3.5 Export
 Key](#chacha20-poly1305-operations-export-key)
 6. [11.3.6 Get key
 length](#chacha20-poly1305-operations-get-key-length)
14. [12. SHA-3](#sha3)
 1. [12.1 Description](#sha3-description)
 2. [12.2 Registration](#sha3-registration)
 3. [12.3 Operations](#sha3-operations)
 1. [12.3.1 Digest](#sha3-operations-digest)
15. [13. cSHAKE](#cshake)
 1. [13.1 Description](#cshake-description)
 2. [13.2 Registration](#cshake-registration)
 3. [13.3 [`CShakeParams`]{idl="dictionary"
 }
 dictionary](#cshake-params)
 4. [13.4 Operations](#cshake-operations)
 1. [13.4.1 Digest](#cshake-operations-digest)
16. [14. TurboSHAKE](#turboshake)
 1. [14.1 Description](#turboshake-description)
 2. [14.2 Registration](#turboshake-registration)
 3. [14.3 [`TurboShakeParams`]{idl="dictionary"
 }
 dictionary](#turboshake-params)
 4. [14.4 Operations](#turboshake-operations)
 1. [14.4.1 Digest](#turboshake-operations-digest)
17. [15. KangarooTwelve](#kangarootwelve)
 1. [15.1 Description](#kangarootwelve-description)
 2. [15.2 Registration](#kangarootwelve-registration)
 3. [15.3 [`KangarooTwelveParams`]{idl="dictionary"

 } dictionary](#kangarootwelve-params)
 4. [15.4 Operations](#kangarootwelve-operations)
 1. [15.4.1 Digest](#kangarootwelve-operations-digest)
18. [16. KMAC](#kmac)
 1. [16.1 Description](#kmac-description)
 2. [16.2 Registration](#kmac-registration)
 3. [16.3 [`KmacKeyGenParams`]{idl="dictionary"
 }
 dictionary](#kmac-keygen-params)
 4. [16.4 [`KmacImportParams`]{idl="dictionary"
 }
 dictionary](#kmac-importparams)
 5. [16.5 [`KmacKeyAlgorithm`]{idl="dictionary"
 }
 dictionary](#KmacKeyAlgorithm-dictionary)
 6. [16.6 [`KmacParams`]{idl="dictionary"
 }
 dictionary](#kmac-params)
 7. [16.7 Operations](#kmac-operations)
 1. [16.7.1 Sign](#kmac-operations-sign)
 2. [16.7.2 Verify](#kmac-operations-verify)
 3. [16.7.3 Generate
 Key](#kmac-operations-generate-key)
 4. [16.7.4 Import Key](#kmac-operations-import-key)
 5. [16.7.5 Export Key](#kmac-operations-export-key)
 6. [16.7.6 Get key
 length](#kmac-operations-get-key-length)
19. [17. Argon2](#argon2)
 1. [17.1 Description](#argon2-description)
 2. [17.2 Registration](#argon2-registration)
 3. [17.3 [`Argon2Params`]{idl="dictionary"
 }
 dictionary](#argon2-params)
 4. [17.4 Operations](#argon2-operations)
 1. [17.4.1 Derive
 Bits](#argon2-operations-derive-bits)
 2. [17.4.2 Import key](#argon2-operations-import-key)
 3. [17.4.3 Get key
 length](#argon2-operations-get-key-length)
20. [18. IANA Considerations](#iana-section)
 1. [18.1 JSON Web Signature and Encryption Algorithms
 Registration](#iana-section-jws-jwa)
 2. [18.2 JSON Web Key
 Operations](#iana-section-key-operations)
21. [19. Adoption Guidance](#adoption-guidance)
22. [20. Usage Example](#usage-example)
23. [A. Mapping between JSON Web Key / JSON Web
 Algorithm](#jwk-mapping)
 1. [A.1 Algorithm mappings](#algorithm-mappings)
24. [B. Mapping between Algorithm and PKCS#8
 PrivateKeyInfo](#pkcs8-mapping)
25. [C. Mapping between Algorithm and
 SubjectPublicKeyInfo](#spki-mapping)
26. [D. Conformance](#conformance)
27. [E. References](#references)
 1. [E.1 Normative references](#normative-references)
 2. [E.2 Informative references](#informative-references)

::: header-wrapper
## 1. Introduction

*This section is non-normative.*

This proposal aims to modernize the set of cryptographic algorithms
available in the [Web Cryptography
API](#bib-webcrypto "Web Cryptography API Level 2"), such that web applications can make use of
post-quantum secure and performant cryptographic algorithms. To this
end, the following cryptographic algorithms are added:

- [ML-KEM](#ml-kem)
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\]
- [Hybrid KEMs](#hybrid-kems)
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\]
- [ML-DSA](#ml-dsa)
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\]
- [SLH-DSA](#slh-dsa)
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]
- [AES-OCB](#aes-ocb)
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\]
- [ChaCha20-Poly1305](#chacha20-poly1305)
 \[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\]
- [SHA3-256, SHA3-384, and SHA3-512](#sha3)
 \[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\]
- [cSHAKE128, cSHAKE256](#cshake), [KMAC128, and KMAC256](#kmac)
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\]
- [TurboSHAKE128, TurboSHAKE256](#turboshake), [KT128, and
 KT256](#kangarootwelve)
 \[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\]
- [Argon2d, Argon2i, and Argon2id](#argon2)
 \[[RFC9106](#bib-rfc9106 "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications")\]

To accommodate the usage of ML-KEM, Hybrid KEMs, and possibly future
other KEMs, this proposal introduces functions for key encapsulation and
decapsulation;
[`SubtleCrypto.encapsulateKey`](#dfn-SubtleCrypto-method-encapsulateKey),
[`SubtleCrypto.encapsulateBits`](#dfn-SubtleCrypto-method-encapsulateBits),
[`SubtleCrypto.decapsulateKey`](#dfn-SubtleCrypto-method-decapsulateKey)
and
[`SubtleCrypto.decapsulateBits`](#dfn-SubtleCrypto-method-decapsulateBits).

Additionally, this proposal introduces the
[`SubtleCrypto.getPublicKey`](#dfn-SubtleCrypto-method-getPublicKey)
function, which provides a convenient way to derive a public key from an
asymmetric private key, eliminating the need to store both the public
and private key separately when only the private key is needed.

Finally, this proposal aims to make feature detection easier, by adding
a
[`SubtleCrypto.supports`](#dfn-SubtleCrypto-method-supports)
function, which can be used to detect whether a given algorithm
identifier (including any parameters) is supported for the given
operation.

::: header-wrapper
## 2. Specification Conventions

This specification follows the
[conventions](https://www.w3.org/TR/webcrypto-2/#algorithm-conventions)
laid out in Section 18.3 of
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\]. None of the algorithms defined here are required
to be implemented, but if a conforming User Agent implements an
algorithm, it *MUST* implement all of the supported operations specified
in this document, and must perform the steps to [define an
algorithm](https://www.w3.org/TR/webcrypto-2/#concept-define-an-algorithm)
specified in section 18.4.3 of
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\] for each of the supported operations.

In addition to the [supported
operations](https://www.w3.org/TR/webcrypto-2/#supported-operation)
defined in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\], this specification makes use of the following
operations:

- encapsulate
- decapsulate
- get shared key length

::: header-wrapper
### 2.1 Keccak bit strings

The [Keccak encoding] of a bit string is the [byte
sequence](https://infra.spec.whatwg.org/#byte-sequence)
obtained by dividing the bit string into consecutive groups of eight
bits and interpreting each group in least-significant-bit-first order:
the first bit has weight 2^0^, the second has weight 2^1^, and so on. If
the final group has fewer than eight bits, its bits occupy the least
significant positions of the final byte and the remaining most
significant positions are set to zero. The encoding of the empty bit
string is the empty byte sequence.

The [Keccak decoding] of a [byte
sequence](https://infra.spec.whatwg.org/#byte-sequence)
is the bit string obtained by reading each byte in sequence, from its
least significant bit to its most significant bit. The decoding of the
empty byte sequence is the empty bit string.

A byte-oriented implementation of the Keccak family of functions (SHA-3,
cSHAKE, and KMAC) will likely already implement this encoding, in which
case no special conversion steps are needed when calling them. These
encoding and decoding steps are solely needed to interface with the
bit-oriented definitions in
\[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\] and
\[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\].

::: header-wrapper
## 3. Partial SubtleCrypto interface

This section extends the
[`SubtleCrypto`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto) interface of
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\].

```
WebIDL

 [SecureContext,Exposed=(Window,Worker)]
partial interface SubtleCrypto {
 Promise<EncapsulatedKey> encapsulateKey(
 AlgorithmIdentifier encapsulationAlgorithm,
 CryptoKey encapsulationKey,
 AlgorithmIdentifier sharedKeyAlgorithm,
 boolean extractable,
 sequence<KeyUsage> keyUsages
 );
 Promise<EncapsulatedBits> encapsulateBits(
 AlgorithmIdentifier encapsulationAlgorithm,
 CryptoKey encapsulationKey
 );

 Promise<CryptoKey> decapsulateKey(
 AlgorithmIdentifier decapsulationAlgorithm,
 CryptoKey decapsulationKey,
 BufferSource ciphertext,
 AlgorithmIdentifier sharedKeyAlgorithm,
 boolean extractable,
 sequence<KeyUsage> keyUsages
 );
 Promise<ArrayBuffer> decapsulateBits(
 AlgorithmIdentifier decapsulationAlgorithm,
 CryptoKey decapsulationKey,
 BufferSource ciphertext
 );

 Promise<CryptoKey> getPublicKey(
 CryptoKey key,
 sequence<KeyUsage> keyUsages
 );

 static boolean supports(DOMString operation,
 AlgorithmIdentifier algorithm,
 optional [EnforceRange] unsigned long? length = null);
 static boolean supports(DOMString operation,
 AlgorithmIdentifier algorithm,
 AlgorithmIdentifier additionalAlgorithm);
};
```

::: header-wrapper
### 3.1 Data Types

::: header-wrapper
#### 3.1.1 Key Formats

This specification replaces the definition of
[`KeyFormat`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyFormat) in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\] with the following:

```
WebIDL

 enum KeyFormat { "raw-public", "raw-private", "raw-seed", "raw-secret", "raw", "spki", "pkcs8", "jwk" };
```

This specification specifies a number of new [recognized key format
values](https://www.w3.org/TR/webcrypto-2/#dfn-RecognizedKeyFormats):

[`raw-public`]
: An unformatted sequence of public key bytes.

[`raw-private`]
: An unformatted sequence of private key bytes.

[`raw-seed`]
: An unformatted sequence of private key seed bytes.

[`raw-secret`]
: An unformatted sequence of secret key bytes.

For all existing symmetric algorithms in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\],
\"[`raw-secret`](#dom-keyformat-raw-secret)\" acts as an alias of
\"[`raw`](#dom-keyformat-raw)\".

For all existing asymmetric algorithms in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\],
\"[`raw-public`](#dom-keyformat-raw-public)\" acts as an alias of
\"[`raw`](#dom-keyformat-raw)\".

In the
[`deriveKey`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-deriveKey)`()` method, in the import key step,
\"[`raw-secret`](#dom-keyformat-raw-secret)\" must be used as the format instead of
\"[`raw`](#dom-keyformat-raw)\".

::: header-wrapper
#### 3.1.2 Key Usages

This specification replaces the definition of
[`KeyUsage`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyUsage) in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\] with the following:

```
WebIDL

 enum KeyUsage { "encrypt", "decrypt", "sign", "verify", "deriveKey", "deriveBits", "wrapKey", "unwrapKey", "encapsulateKey", "encapsulateBits", "decapsulateKey", "decapsulateBits" };
```

This specification specifies a number of new [recognized key usage
values](https://www.w3.org/TR/webcrypto-2/#dfn-RecognizedKeyUsage):

[`encapsulateKey`]
: Enable using the key with
 [`SubtleCrypto`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto).[`encapsulateKey`](#dfn-SubtleCrypto-method-encapsulateKey).

[`encapsulateBits`]
: Enable using the key with
 [`SubtleCrypto`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto).[`encapsulateBits`](#dfn-SubtleCrypto-method-encapsulateBits).

[`decapsulateKey`]
: Enable using the key with
 [`SubtleCrypto`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto).[`decapsulateKey`](#dfn-SubtleCrypto-method-decapsulateKey).

[`decapsulateBits`]
: Enable using the key with
 [`SubtleCrypto`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto).[`decapsulateBits`](#dfn-SubtleCrypto-method-decapsulateBits).

::: header-wrapper
### 3.2 Methods and Parameters

::: header-wrapper
#### 3.2.1 The encapsulateKey method

[`encapsulateKey(``encapsulationAlgorithm``, ``encapsulationKey``, ``sharedKeyAlgorithm``, ``extractable``, ``usages``)`] method encapsulates a key and
returns an
[`EncapsulatedKey`](#dfn-EncapsulatedKey) object. It behaves as
follows:

1. Let `encapsulationAlgorithm`,
 `encapsulationKey`, `sharedKeyAlgorithm`,
 `extractable` and `usages` be the
 `encapsulationAlgorithm`, `encapsulationKey`, `sharedKeyAlgorithm`,
 `extractable` and `keyUsages` parameters passed to the
 [`encapsulateKey`](#dfn-SubtleCrypto-method-encapsulateKey)`()` method,
 respectively.

2. Let `normalizedEncapsulationAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `encapsulationAlgorithm` and `op` set
 to \"`encapsulate`\".

3. If an error occurred, return a Promise rejected with
 `normalizedEncapsulationAlgorithm`.

4. Let `normalizedSharedKeyAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `sharedKeyAlgorithm` and `op` set to
 \"`importKey`\".

5. If an error occurred, return a Promise rejected with
 `normalizedSharedKeyAlgorithm`.

6. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)
 of [this](https://webidl.spec.whatwg.org/#this).

7. Let `promise` be a new Promise.

8. Return `promise` and perform the remaining steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).

9. If the following steps or referenced procedures say to
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error, [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to reject
 `promise` with the returned error; and then [terminate
 the
 algorithm](https://www.w3.org/TR/webcrypto-2/#terminate-the-algorithm).

10. If the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedEncapsulationAlgorithm` is not equal
 to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `encapsulationKey` then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

11. If the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `encapsulationKey` does not contain an
 entry that is \"`encapsulateKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

12. Let `encapsulatedBits` be the result of performing the
 encapsulate operation specified by the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `encapsulationKey` using
 `encapsulationKey`.

13. Let `sharedKey` be the result of performing the import
 key operation specified by `normalizedSharedKeyAlgorithm`
 using
 \"[`raw-secret`](#dom-keyformat-raw-secret)\" as `format`, the
 [`sharedKey`](#dfn-EncapsulatedBits-sharedKey) field of `encapsulatedBits`
 as `keyData`, `sharedKeyAlgorithm` as
 `algorithm` and using `extractable` and
 `usages`.

14. If `usages` is empty, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

15. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `sharedKey` to `extractable`.

16. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `sharedKey` to the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

17. Let `encapsulatedKey` be a new
 [`EncapsulatedKey`](#dfn-EncapsulatedKey) dictionary with
 [`sharedKey`](#dfn-EncapsulatedKey-sharedKey) set to `sharedKey` and
 [`ciphertext`](#dfn-EncapsulatedKey-ciphertext) set to the
 [`ciphertext`](#dfn-EncapsulatedBits-ciphertext) field of
 `encapsulatedBits`.

18. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to perform the remaining
 steps.

19. Let `result` be the result of converting
 `encapsulatedKey` to an ECMAScript Object in
 `realm`, as defined by
 \[[WebIDL](#bib-webidl "Web IDL Standard")\].

20. Resolve `promise` with `result`.

::: header-wrapper
#### 3.2.2 The encapsulateBits method

[`encapsulateBits(``encapsulationAlgorithm``, ``encapsulationKey``)`] method encapsulates a key and
returns an
[`EncapsulatedBits`](#dfn-EncapsulatedBits) object. It behaves
as follows:

1. Let `encapsulationAlgorithm` and
 `encapsulationKey` be the `encapsulationAlgorithm` and
 `encapsulationKey` parameters passed to the
 [`encapsulateBits`](#dfn-SubtleCrypto-method-encapsulateBits)`()` method,
 respectively.

2. Let `normalizedEncapsulationAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `encapsulationAlgorithm` and `op` set
 to \"`encapsulate`\".

3. If an error occurred, return a Promise rejected with
 `normalizedEncapsulationAlgorithm`.

4. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)
 of [this](https://webidl.spec.whatwg.org/#this).

5. Let `promise` be a new Promise.

6. Return `promise` and perform the remaining steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).

7. If the following steps or referenced procedures say to
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error, [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to reject
 `promise` with the returned error; and then [terminate
 the
 algorithm](https://www.w3.org/TR/webcrypto-2/#terminate-the-algorithm).

8. If the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedEncapsulationAlgorithm` is not equal
 to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `encapsulationKey` then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

9. If the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `encapsulationKey` does not contain an
 entry that is \"`encapsulateBits`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

10. Let `encapsulatedBits` be the result of performing the
 encapsulate operation specified by the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `encapsulationKey` using
 `encapsulationKey`.

11. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to perform the remaining
 steps.

12. Let `result` be the result of converting
 `encapsulatedBits` to an ECMAScript Object in
 `realm`, as defined by
 \[[WebIDL](#bib-webidl "Web IDL Standard")\].

13. Resolve `promise` with `result`.

::: header-wrapper
#### 3.2.3 The decapsulateKey method

[`decapsulateKey(``decapsulationAlgorithm``, ``decapsulationKey``, ``ciphertext``, ``sharedKeyAlgorithm``, ``extractable``, ``usages``)`] method decapsulates a key and
returns a
[`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object. It behaves as follows:

1. Let `decapsulationAlgorithm`,
 `decapsulationKey`, `sharedKeyAlgorithm`,
 `extractable` and `usages` be the
 `decapsulationAlgorithm`, `decapsulationKey`, `sharedKeyAlgorithm`,
 `extractable` and `keyUsages` parameters passed to the
 [`decapsulateKey`](#dfn-SubtleCrypto-method-decapsulateKey)`()` method,
 respectively.

2. Let `normalizedDecapsulationAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `decapsulationAlgorithm` and `op` set
 to \"`decapsulate`\".

3. If an error occurred, return a Promise rejected with
 `normalizedDecapsulationAlgorithm`.

4. Let `normalizedSharedKeyAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `sharedKeyAlgorithm` and `op` set to
 \"`importKey`\".

5. If an error occurred, return a Promise rejected with
 `normalizedSharedKeyAlgorithm`.

6. Let `ciphertext` be the result of [getting a copy of the
 bytes held
 by](https://webidl.spec.whatwg.org/#dfn-get-buffer-source-copy) the `ciphertext` parameter
 passed to the
 [`decapsulateKey`](#dfn-SubtleCrypto-method-decapsulateKey)`()` method.

7. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)
 of [this](https://webidl.spec.whatwg.org/#this).

8. Let `promise` be a new Promise.

9. Return `promise` and perform the remaining steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).

10. If the following steps or referenced procedures say to
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error, [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to reject
 `promise` with the returned error; and then [terminate
 the
 algorithm](https://www.w3.org/TR/webcrypto-2/#terminate-the-algorithm).

11. If the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedDecapsulationAlgorithm` is not equal
 to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `decapsulationKey` then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

12. If the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `decapsulationKey` does not contain an
 entry that is \"`decapsulateKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

13. Let `decapsulatedBits` be the result of performing the
 decapsulate operation specified by the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `decapsulationKey` using
 `decapsulationKey` and `ciphertext`.

14. Let `sharedKey` be the result of performing the import
 key operation specified by `normalizedSharedKeyAlgorithm`
 using
 \"[`raw-secret`](#dom-keyformat-raw-secret)\" as `format`, the
 `decapsulatedBits` as `keyData`,
 `sharedKeyAlgorithm` as `algorithm` and using
 `extractable` and `usages`.

15. If `usages` is empty, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

16. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `sharedKey` to `extractable`.

17. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `sharedKey` to the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

18. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to perform the remaining
 steps.

19. Let `result` be the result of converting
 `sharedKey` to an ECMAScript Object in
 `realm`, as defined by
 \[[WebIDL](#bib-webidl "Web IDL Standard")\].

20. Resolve `promise` with `result`.

::: header-wrapper
#### 3.2.4 The decapsulateBits method

[`decapsulateBits(``decapsulationAlgorithm``, ``decapsulationKey``, ``ciphertext``)`] method decapsulates a key and
returns an
[`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) object. It behaves as follows:

1. Let `decapsulationAlgorithm` and
 `decapsulationKey` be the `decapsulationAlgorithm` and
 `decapsulationKey` parameters passed to the
 [`decapsulateBits`](#dfn-SubtleCrypto-method-decapsulateBits)`()` method,
 respectively.

2. Let `normalizedDecapsulationAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `decapsulationAlgorithm` and `op` set
 to \"`decapsulate`\".

3. If an error occurred, return a Promise rejected with
 `normalizedDecapsulationAlgorithm`.

4. Let `ciphertext` be the result of [getting a copy of the
 bytes held
 by](https://webidl.spec.whatwg.org/#dfn-get-buffer-source-copy) the `ciphertext` parameter
 passed to the
 [`decapsulateBits`](#dfn-SubtleCrypto-method-decapsulateBits)`()` method.

5. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)
 of [this](https://webidl.spec.whatwg.org/#this).

6. Let `promise` be a new Promise.

7. Return `promise` and perform the remaining steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).

8. If the following steps or referenced procedures say to
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error, [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to reject
 `promise` with the returned error; and then [terminate
 the
 algorithm](https://www.w3.org/TR/webcrypto-2/#terminate-the-algorithm).

9. If the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedDecapsulationAlgorithm` is not equal
 to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `decapsulationKey` then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

10. If the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `decapsulationKey` does not contain an
 entry that is \"`decapsulateBits`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

11. Let `decapsulatedBits` be the result of performing the
 decapsulate operation specified by the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `decapsulationKey` using
 `decapsulationKey` and `ciphertext`.

12. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to perform the remaining
 steps.

13. Let `result` be the result of
 [creating](https://webidl.spec.whatwg.org/#arraybuffer-create) an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) in `realm`, containing
 `decapsulatedBits`.

14. Resolve `promise` with `result`.

::: header-wrapper
#### 3.2.5 The getPublicKey method

[`getPublicKey(``key``, ``usages``)`] method returns the public key
corresponding to a given private key. It behaves as follows:

1. Let `key` and `usages` be the `key` and
 `keyUsages` parameters passed to the
 [`getPublicKey`](#dfn-SubtleCrypto-method-getPublicKey)`()` method,
 respectively.

2. Let `algorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

3. If the cryptographic algorithm identified by `algorithm`
 does not support deriving a public key from a private key, then
 return a Promise rejected with a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Let `realm` be the [relevant
 realm](https://html.spec.whatwg.org/multipage/webappapis.html#concept-relevant-realm)
 of [this](https://webidl.spec.whatwg.org/#this).

5. Let `promise` be a new Promise.

6. Return `promise` and perform the remaining steps [in
 parallel](https://html.spec.whatwg.org/multipage/infrastructure.html#in-parallel).

7. If the following steps or referenced procedures say to
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error, [queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to reject
 `promise` with the returned error; and then [terminate
 the
 algorithm](https://www.w3.org/TR/webcrypto-2/#terminate-the-algorithm).

8. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

9. If `usages` contains an entry which is not supported for
 a public key by the algorithm identified by `algorithm`,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

10. Let `publicKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the public key corresponding to the
 private key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

11. If an error occurred, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `publicKey` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `publicKey` to `algorithm`.

14. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `publicKey` to true.

15. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `publicKey` to the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

16. [Queue a global
 task](https://html.spec.whatwg.org/multipage/webappapis.html#queue-a-global-task)
 on the [crypto task
 source](https://www.w3.org/TR/webcrypto-2/#dfn-crypto-task-source),
 given `realm`\'s global object, to perform the remaining
 steps.

17. Let `result` be the result of converting
 `publicKey` to an ECMAScript Object in
 `realm`, as defined by
 \[[WebIDL](#bib-webidl "Web IDL Standard")\].

18. Resolve `promise` with `result`.

::: header-wrapper
#### 3.2.6 The supports method

[`supports(``operation``, ``algorithm``, ``length``)`] method returns a boolean indicating
whether the implementation supports the given operation using the
specified
[`AlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-algorithmidentifier), with an optional `length` parameter to
indicate the number of bits to be derived when `operation` is
\"`deriveBits`\". It behaves as follows:

1. If `operation` is not one of \"`encrypt`\",
 \"`decrypt`\", \"`sign`\", \"`verify`\", \"`digest`\",
 \"`generateKey`\", \"`deriveKey`\", \"`deriveBits`\",
 \"`importKey`\", \"`exportKey`\", \"`wrapKey`\", \"`unwrapKey`\",
 \"`encapsulateKey`\", \"`encapsulateBits`\", \"`decapsulateKey`\",
 \"`decapsulateBits`\" or \"`getPublicKey`\", return false.

2. Return the result of [checking support for an
 algorithm](#dfn-check-support-for-algorithm), with `op` set to
 `operation`, `alg` set to `algorithm`, and
 `length` set to `length`.

The
[`supports(``operation``, ``algorithm``, ``additionalAlgorithm``)`] method returns a boolean indicating
whether the implementation supports the given operation using the
specified
[`AlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-algorithmidentifier). The additional algorithm indicates the type
of key to be derived when `operation` is \"`deriveKey`\", the type of
key to be exported before wrapping when `operation` is \"`wrapKey`\",
and the type of key to be imported after unwrapping when `operation` is
\"`unwrapKey`\". It behaves as follows:

1. If `operation` is not one of \"`encrypt`\",
 \"`decrypt`\", \"`sign`\", \"`verify`\", \"`digest`\",
 \"`generateKey`\", \"`deriveKey`\", \"`deriveBits`\",
 \"`importKey`\", \"`exportKey`\", \"`wrapKey`\", \"`unwrapKey`\",
 \"`encapsulateKey`\", \"`encapsulateBits`\", \"`decapsulateKey`\",
 \"`decapsulateBits`\" or \"`getPublicKey`\", return false.

2.

 If `operation` is \"`deriveKey`\":

 : If
 [normalizing](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm)
 `additionalAlgorithm` with `op` set to
 \"`importKey`\" results in an error, or [determining support
 from operation
 steps](#dfn-determine-support-from-operation-steps) with `op` set to
 \"`importKey`\", `normalizedAlgorithm` set to the result, and
 `length` set to null returns false, return false.

 ::::
 :::
 Note
 :::

 Unknown parameters of `additionalAlgorithm` are
 instead checked below, using the \"`get key length`\"
 parameters, which are a superset of the \"`importKey`\"
 parameters for all algorithms.
 ::::

 If `operation` is \"`unwrapKey`\":

 : If the result of [checking support for an
 algorithm](#dfn-check-support-for-algorithm) with `op` set to
 \"`importKey`\" and `alg` set to
 `additionalAlgorithm` is false, return false.

 If `operation` is \"`wrapKey`\":

 : If the result of [checking support for an
 algorithm](#dfn-check-support-for-algorithm) with `op` set to
 \"`exportKey`\" and `alg` set to
 `additionalAlgorithm` is false, return false.

3.

 If `operation` is \"`encapsulateKey`\" or \"`decapsulateKey`\":

 : 1. Let `normalizedAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `algorithm` and `op` set to
 \"`get shared key length`\".

 2. If an error occurred, return false.

 3. Let `sharedKeyLength` be the result of performing
 the get shared key length algorithm specified by
 `normalizedAlgorithm` using
 `algorithm`.

 4. Let `normalizedAdditionalAlgorithm` be the result
 of [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `additionalAlgorithm` and `op`
 set to \"`importKey`\".

 5. If an error occurred, return false.

 6. If the result of [checking for unknown algorithm
 parameters](#dfn-check-for-unknown-algorithm-parameters) with `alg` set
 to `additionalAlgorithm` and
 `normalizedAlgorithm` set to
 `normalizedAdditionalAlgorithm` is false, return
 false.

 7. If the result of [determining support from operation
 steps](#dfn-determine-support-from-operation-steps) with `op` set
 to \"`importKey`\" and `normalizedAlgorithm` set to
 `normalizedAdditionalAlgorithm`, and `length` set
 to null is false, return false.

 8. If the import key operation specified by
 `normalizedAdditionalAlgorithm` would
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an error for every value of `keyData` that is a
 [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 whose length in bits is `sharedKeyLength` when
 `format` is
 \"[`raw-secret`](#dom-keyformat-raw-secret)\", return false.

4. Let `length` be null.

5.

 If `operation` is \"`deriveKey`\":

 : 1. If the result of [checking support for an
 algorithm](#dfn-check-support-for-algorithm) with `op` set to
 \"`get key length`\" and `alg` set to
 `additionalAlgorithm` is false, return false.

 2. Let `normalizedAdditionalAlgorithm` be the result
 of [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `additionalAlgorithm` and `op`
 set to \"`get key length`\".

 3. Let `length` be the result of performing the get
 key length algorithm specified by
 `additionalAlgorithm` using
 `normalizedAdditionalAlgorithm`.

 4. Set `operation` to \"`deriveBits`\".

6. Return the result of [checking support for an
 algorithm](#dfn-check-support-for-algorithm), with `op` set to
 `operation`, `alg` set to `algorithm`, and
 `length` set to `length`.

::: header-wrapper
### 3.3 Checking support for an algorithm

The [check support for an algorithm] algorithm
defines a process for checking whether the given algorithm is supported
for the given operation. Its input is an operation name `op`,
an
[`AlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-algorithmidentifier) `alg`, and a `length`
parameter. Its output is a boolean. It behaves as follows:

1. If `op` is \"`encapsulateKey`\" or \"`encapsulateBits`\",
 set `op` to \"`encapsulate`\".

2. If `op` is \"`decapsulateKey`\" or \"`decapsulateBits`\",
 set `op` to \"`decapsulate`\".

3.

 If `op` is \"`getPublicKey`\":

 : 1. Let `normalizedAlgorithm` be the result of
 [normalizing an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `alg` and `op` set to
 \"`exportKey`\".

 2. If an error occurred, return false.

 3. If the result of [checking for unknown algorithm
 parameters](#dfn-check-for-unknown-algorithm-parameters) with `alg` set
 to `alg` and `normalizedAlgorithm` set to
 `normalizedAlgorithm` is false, return false.

 4. If the cryptographic algorithm identified by
 `normalizedAlgorithm` does not support deriving a
 public key from a private key, then return false.

 5. Otherwise, return true.

4. Let `normalizedAlgorithm` be the result of [normalizing
 an
 algorithm](https://www.w3.org/TR/webcrypto-2/#dfn-normalize-an-algorithm),
 with `alg` set to `alg` and `op` set to `op`.

5.

 If an error occurred:

 : 1. If `op` is \"`wrapKey`\", return the result of
 [checking support for an
 algorithm](#dfn-check-support-for-algorithm) with `op` set to
 \"`encrypt`\" and `alg` set to `alg`.

 2. If `op` is \"`unwrapKey`\", return the result of
 [checking support for an
 algorithm](#dfn-check-support-for-algorithm) with `op` set to
 \"`decrypt`\" and `alg` set to `alg`.

 3. Otherwise, return false.

6. If the result of [checking for unknown algorithm
 parameters](#dfn-check-for-unknown-algorithm-parameters) with `alg` set to
 `alg` and `normalizedAlgorithm` set to
 `normalizedAlgorithm` is false, return false.

7. Return the result of [determining support from operation
 steps](#dfn-determine-support-from-operation-steps), with `op` set to
 `op`, `normalizedAlgorithm` set to
 `normalizedAlgorithm`, and `length` set to
 `length`.

The [check for unknown algorithm
parameters] algorithm checks
whether an
[`AlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-algorithmidentifier) `alg` contains any parameters that
were not recognized when normalizing it to
`normalizedAlgorithm`, such as parameters added by future
versions of this specification. It behaves as follows:

1. If `alg` is not an object, return true.

2. For each own property key `key` of `alg` that
 is a string:

 1. If `key` is not the identifier of a member of the IDL
 dictionary type that `alg` was converted to when
 normalizing it (or one of its inherited dictionaries), return
 false.

 2. If that member is of the type
 [`HashAlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-hashalgorithmidentifier) or
 [`AlgorithmIdentifier`](https://www.w3.org/TR/webcrypto-2/#dom-algorithmidentifier) and is present on
 `normalizedAlgorithm`, and the result of [checking
 for unknown algorithm
 parameters](#dfn-check-for-unknown-algorithm-parameters) with `alg` set to
 the `key` property of `alg` and
 `normalizedAlgorithm` set to the corresponding member of
 `normalizedAlgorithm` is false, return false.

3. Return true.

The [determine support from operation
steps] algorithm determines whether the
operation steps for a normalized algorithm indicate support. Its input
is an operation name `op`, an
[`Algorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-Algorithm) `normalizedAlgorithm`, and a
`length` parameter. Its output is a boolean. It behaves as
follows:

1. If the specified operation or normalized algorithm (or one of its
 parameter values) is expected to fail (for any key and/or data) for
 an implementation-specific reason (e.g. known nonconformance to the
 specification), return false.

2. If `op` is \"`generateKey`\" or \"`importKey`\", let
 `usages` be the empty list.

3. For each of the steps of the operation specified by `op`
 of the algorithm specified by `normalizedAlgorithm`:

 If the step says to [throw](https://webidl.spec.whatwg.org/#dfn-throw) an error:
 : Return false.

 If the step says to generate a key:
 : Return true.

 If the step relies on an unavailable parameter, such as `key`, `plaintext` or `ciphertext`:
 : Return true.

 If the step says to return a value:
 : Return true.

 Otherwise:
 : Execute the step.

 ::::
 :::
 Note
 :::

 The steps in the referenced algorithm may access the
 `normalizedAlgorithm`, `length`, and
 `usages` variables from this context.
 ::::

4. [Assert](https://infra.spec.whatwg.org/#assert):
 this step is never reached, because one of the steps of the
 operation will have said to return a value or throw an error,
 causing us to return true or false, respectively.

::: header-wrapper
## 4. Encapsulation dictionaries

```
WebIDL

 dictionary EncapsulatedKey {
 CryptoKey sharedKey;
 ArrayBuffer ciphertext;
};

dictionary EncapsulatedBits {
 ArrayBuffer sharedKey;
 ArrayBuffer ciphertext;
};
```

The [`EncapsulatedKey`] dictionary represents an
encapsulated key comprised of a
[`sharedKey`] and a
[`ciphertext`].

The [`EncapsulatedBits`] dictionary represents encapsulated
key bits comprised of a [`sharedKey`] and a
[`ciphertext`].

::: header-wrapper
## 5. Partial JsonWebKey dictionary

```
WebIDL

 partial dictionary JsonWebKey {
 // The following fields are defined in RFC 9964
 DOMString pub;
 DOMString priv;
};
```

This extension of the
[`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary defined in
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\] provides a way to represent keys with the \"AKP\"
key type defined in
\[[RFC9964](#bib-rfc9964 "ML-DSA for JSON Object Signing and Encryption (JOSE) and CBOR Object Signing and Encryption (COSE)")\].

::: header-wrapper
## 6. ML-KEM

::: header-wrapper
### 6.1 Description

*This section is non-normative.*

This describes using ML-KEM for key encapsulation and decapsulation, as
specified by
\[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\].

::: header-wrapper
### 6.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm are \"`ML-KEM-512`\", \"`ML-KEM-768`\" and
\"`ML-KEM-1024`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ---------------------------------------------------------------------------- ---------------------------------------------------------------------------------------------------------------------------------
 encapsulate None [`EncapsulatedBits`](#dfn-EncapsulatedBits)
 decapsulate None [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 get shared key length None Integer
 generateKey None [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object

::: header-wrapper
### 6.3 JSON Web Key Representation

ML-KEM keys use the \"AKP\" (Algorithm Key Pair) key type defined in
\[[RFC9964](#bib-rfc9964 "ML-DSA for JSON Object Signing and Encryption (JOSE) and CBOR Object Signing and Encryption (COSE)")\] for JWK representation. The \"alg\" (algorithm)
parameter identifies the specific ML-KEM parameter set. The public key
is carried in the \"pub\" parameter. If a private key is included, it is
represented using the \"priv\" parameter. When expressed in JWK, all key
parameters are base64url encoded.

::: header-wrapper
### 6.4 Operations

::: header-wrapper
#### 6.4.1 Encapsulate

1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

2. Perform the encapsulation key check described in Section 7.2 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\] with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm`, using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `ek`
 input parameter.

 :::::
 :::
 Note
 :::

 :::
 The result of this check may be cached or precomputed for the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object if desirable for performance.
 :::
 :::::

3. If the encapsulation key check failed,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `sharedKey` and `ciphertext` be the
 outputs that result from performing the ML-KEM.Encaps function
 described in Section 7.2 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\] with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm`, using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `ek` input
 parameter.

5. If the ML-KEM.Encaps function returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Let `result` be a new
 [`EncapsulatedBits`](#dfn-EncapsulatedBits) dictionary.

7. Set the
 [`sharedKey`](#dfn-EncapsulatedBits-sharedKey) attribute of `result` to
 the result of
 [creating](https://webidl.spec.whatwg.org/#arraybuffer-create) an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) containing `sharedKey`.

8. Set the
 [`ciphertext`](#dfn-EncapsulatedBits-ciphertext) attribute of `result` to
 the result of
 [creating](https://webidl.spec.whatwg.org/#arraybuffer-create) an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) containing `ciphertext`.

9. Return `result`.

::: header-wrapper
#### 6.4.2 Decapsulate

1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

2. Perform the decapsulation input check described in Section 7.3 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\] with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm`, using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `dk`
 input parameter, and `ciphertext` as the `c` input parameter.

 :::::
 :::
 Note
 :::

 :::
 The result of the decapsulation key type check and the hash check
 may be cached or precomputed for the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object if desirable for performance.
 :::
 :::::

3. If the decapsulation input check failed,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `sharedKey` be the output that results from
 performing the ML-KEM.Decaps function described in Section 7.3 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\] with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm`, using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `dk` input
 parameter, and `ciphertext` as the `c` input
 parameter.

5. Return `sharedKey`.

::: header-wrapper
#### 6.4.3 Get shared key length

1. Return 256.

::: header-wrapper
#### 6.4.4 Generate Key

1. If `usages` contains an entry which is not one of
 \"`encapsulateKey`\", \"`encapsulateBits`\", \"`decapsulateKey`\" or
 \"`decapsulateBits`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. Generate an ML-KEM key pair, as described in Section 7.1 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 :::::
 :::
 Note
 :::

 :::
 In order to be able to export the seed `(d, z)`, `d` and `z` need to
 be stored as part of the generated key material.
 :::
 :::::

3. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

5. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

6. Let `publicKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the encapsulation key of the generated
 key pair.

7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `publicKey` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `publicKey` to `algorithm`.

9. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `publicKey` to true.

10. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `publicKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and
 `[ "encapsulateKey", "encapsulateBits" ]`.

11. Let `privateKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the decapsulation key of the generated
 key pair.

12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `privateKey` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `privateKey` to `algorithm`.

14. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `privateKey` to
 `extractable`.

15. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `privateKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and
 `[ "decapsulateKey", "decapsulateBits" ]`.

16. Let `result` be a new
 [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair) dictionary.

17. Set the
 [`publicKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-publicKey)
 attribute of `result` to be `publicKey`.

18. Set the
 [`privateKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-privateKey)
 attribute of `result` to be `privateKey`.

19. Return `result`.

::: header-wrapper
#### 6.4.5 Import Key

1. Let `keyData` be the key data to be imported.

2.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If `usages` contains an entry which is not
 \"`encapsulateKey`\" or \"`encapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `spki` be the result of running the [parse a
 subjectPublicKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-spki)
 algorithm over `keyData`.

 3. If an error occurred while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-512`\":

 : Let `expectedOid` be `id-alg-ml-kem-512`
 (2.16.840.1.101.3.4.4.1).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-768`\":

 : Let `expectedOid` be `id-alg-ml-kem-768`
 (2.16.840.1.101.3.4.4.2).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-1024`\":

 : Let `expectedOid` be `id-alg-ml-kem-1024`
 (2.16.840.1.101.3.4.4.3).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `algorithm` AlgorithmIdentifier field of `spki`
 is not equal to `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `algorithm`
 AlgorithmIdentifier field of `spki` is present,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `publicKey` be the ML-KEM public key
 identified by the `subjectPublicKey` field of
 `spki`.

 8. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents `publicKey`.

 9. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 10. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 11. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 12. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If `usages` contains an entry which is not
 \"`decapsulateKey`\" or \"`decapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `privateKeyInfo` be the result of running the
 [parse a
 privateKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-privateKeyInfo)
 algorithm over `keyData`.

 3. If an error occurs while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-512`\":

 : Let `expectedOid` be `id-alg-ml-kem-512`
 (2.16.840.1.101.3.4.4.1).

 Let `asn1Structure` be the ASN.1
 `ML-KEM-512-PrivateKey` structure.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-768`\":

 : Let `expectedOid` be `id-alg-ml-kem-768`
 (2.16.840.1.101.3.4.4.2).

 Let `asn1Structure` be the ASN.1
 `ML-KEM-768-PrivateKey` structure.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-KEM-1024`\":

 : Let `expectedOid` be `id-alg-ml-kem-1024`
 (2.16.840.1.101.3.4.4.3).

 Let `asn1Structure` be the ASN.1
 `ML-KEM-1024-PrivateKey` structure.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `privateKeyAlgorithm` PrivateKeyAlgorithm field of
 `privateKeyInfo` is not equal to
 `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `privateKeyAlgorithm`
 PrivateKeyAlgorithmIdentifier field of
 `privateKeyInfo` is present, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `mlKemPrivateKey` be the result of performing
 the [parse an ASN.1
 structure](https://www.w3.org/TR/webcrypto-2/#concept-parse-an-asn1-structure)
 algorithm, with `data` as the `privateKey` field
 of `privateKeyInfo`, `structure` as
 `asn1Structure`, and `exactData` set
 to true.

 8. If an error occurred while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9. If `mlKemPrivateKey` represents an ML-KEM key in
 the `expandedKey` format, or if `mlKemPrivateKey`
 represents an ML-KEM key in the `both` format and the `both`
 format is not supported, throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 10. If `mlKemPrivateKey` represents an ML-KEM key in
 the `both` format, and the `seed` field does not correspond
 to the `expandedKey` field, throw a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 11. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the ML-KEM private key
 identified by `mlKemPrivateKey`.

 12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 13. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 14. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 15. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If `usages` contains an entry which is not
 \"`encapsulateKey`\" or \"`encapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `data` be `keyData`.

 3. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the ML-KEM public key data
 in `data`.

 4. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 5. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 6. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 7. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If `usages` contains an entry which is not
 \"`decapsulateKey`\" or \"`decapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `data` be `keyData`.

 3. If the length in bits of `data` is not 512 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `privateKey` be the result of performing the
 ML-KEM.KeyGen_internal function described in Section 6.1 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\] with the parameter set indicated by
 the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using the first
 256 bits of `data` as `d` and the last
 256 bits of `data` as `z`.

 5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the ML-KEM private key
 identified by `privateKey`.

 6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 7. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 8. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 9. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`priv`](#dom-jsonwebkey-priv) field of `jwk` is
 present and if `usages` contains an entry which
 is not \"`decapsulateKey`\" or \"`decapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 3. If the
 [`priv`](#dom-jsonwebkey-priv) field of `jwk` is
 not present and if `usages` contains an entry
 which is not \"`encapsulateKey`\" or \"`encapsulateBits`\"
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 4. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`AKP`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 5. If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is not present, or its value does
 not identify the ML-KEM parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 ::::
 :::
 Note
 :::

 The \"alg\" values registered in the [IANA JSON Web
 Signature and Encryption
 Algorithms](https://www.iana.org/assignments/jose/jose.xhtml#web-signature-encryption-algorithms){matched-text="[[[IANA-JOSE-Algorithms]]]"}
 registry for the ML-KEM parameter sets defined by this
 specification are `ML-KEM-512`, `ML-KEM-768`, and
 `ML-KEM-1024`. Implementations should also accept other
 values from this registry that identify a JWE algorithm
 using the same ML-KEM parameter set, provided that the JWE
 algorithm\'s JWK representation is compatible with the
 representation defined here apart from the \"alg\" value.
 Examples include the values proposed in
 \[[draft-ietf-jose-hpke-pq-pqt](#bib-draft-ietf-jose-hpke-pq-pqt "JOSE HPKE PQ & PQ/T Algorithm Registrations")\], once registered.
 ::::

 6. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not equal to
 \"`enc`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\], or it does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9.

 If the [`priv`](#dom-jsonwebkey-priv) field of `jwk` is present:

 : 1. If the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` does not contain a valid base64url
 encoded seed representing an ML-KEM private key,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the ML-KEM
 private key identified by interpreting the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` as a base64url encoded seed.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

 4. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain the base64url
 encoded public key representing the ML-KEM public
 key corresponding to `key`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:

 : 1. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain a valid base64url
 encoded public key representing an ML-KEM public
 key, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the ML-KEM
 public key identified by interpreting the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` as a base64url encoded public key.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

 10. Let `algorithm` be a new instance of a
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 11. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 12. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `key`.

::: header-wrapper
#### 6.4.6 Export Key

1. Let `key` be the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) to be exported.

2. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the
 `SubjectPublicKeyInfo` ASN.1 structure defined in
 \[[RFC5280](#bib-rfc5280 "Internet X.509 Public Key Infrastructure Certificate and Certificate Revocation List (CRL) Profile")\] with the following properties:

 - Set the `algorithm` field to an
 `AlgorithmIdentifier` ASN.1 type with the following
 properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-512`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-512` (2.16.840.1.101.3.4.4.1)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-768`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-768` (2.16.840.1.101.3.4.4.2)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-1024`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-1024` (2.16.840.1.101.3.4.4.3)
 OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `subjectPublicKey` field to
 `keyData`.

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the `PrivateKeyInfo`
 ASN.1 structure defined in
 \[[RFC5208](#bib-rfc5208 "Public-Key Cryptography Standards (PKCS) #8: Private-Key Information Syntax Specification Version 1.2")\] with the following properties:

 - Set the `version` field to `0`.

 - Set the `privateKeyAlgorithm` field to a
 `PrivateKeyAlgorithmIdentifier` ASN.1 type with the
 following properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-512`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-512` (2.16.840.1.101.3.4.4.1)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-768`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-768` (2.16.840.1.101.3.4.4.2)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-1024`\":

 : Set the `algorithm` object identifier to
 the `id-alg-ml-kem-1024` (2.16.840.1.101.3.4.4.3)
 OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `privateKey` field as follows:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-512`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-KEM-512-PrivateKey` ASN.1 type
 that represents the ML-KEM private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-768`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-KEM-768-PrivateKey` ASN.1 type
 that represents the ML-KEM private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-KEM-1024`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-KEM-1024-PrivateKey` ASN.1
 type that represents the ML-KEM private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the raw octets of the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the concatenation of the `d` and
 `z` seed variables of the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 :::::
 :::
 Note
 :::

 :::
 The `d` and `z` values are the seed
 from which the key was generated or imported, as used by
 ML-KEM.KeyGen_internal in Section 6.1 of
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\].
 :::
 :::::

 3. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Set the `kty` attribute of `jwk` to \"`AKP`\".

 4. Set the `alg` attribute of `jwk` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `keyAlgorithm`.

 5. Set the
 [`pub`](#dom-jsonwebkey-pub) attribute of `jwk`
 to the base64url encoded public key corresponding to the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 6.

 If the [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type) internal slot of `key` is \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\":
 : Set the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` to the base64url encoded seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 7. Set the `key_ops` attribute of `jwk` to the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 8. Set the `ext` attribute of `jwk` to the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 9. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Return `result`.

::: header-wrapper
## 7. Hybrid KEMs

::: header-wrapper
### 7.1 Description

*This section is non-normative.*

This describes using hybrid post-quantum/traditional key encapsulation
mechanisms for key encapsulation and decapsulation, as specified by
\[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\].

::: header-wrapper
### 7.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm are \"`MLKEM768-P256`\", \"`MLKEM768-X25519`\" and
\"`MLKEM1024-P384`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ---------------------------------------------------------------------------- ---------------------------------------------------------------------------------------------------------------------------------
 encapsulate None [`EncapsulatedBits`](#dfn-EncapsulatedBits)
 decapsulate None [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 get shared key length None Integer
 generateKey None [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object

::: header-wrapper
### 7.3 JSON Web Key Representation

Hybrid KEM keys use the \"AKP\" (Algorithm Key Pair) key type defined in
\[[RFC9964](#bib-rfc9964 "ML-DSA for JSON Object Signing and Encryption (JOSE) and CBOR Object Signing and Encryption (COSE)")\] for JWK representation. The \"alg\" (algorithm)
parameter identifies the specific hybrid KEM instance. The public key is
carried in the \"pub\" parameter. If a private key is included, it is
represented using the \"priv\" parameter. When expressed in JWK, all key
parameters are base64url encoded.

::: header-wrapper
### 7.4 Operations

::: header-wrapper
#### 7.4.1 Encapsulate

1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

2. Let `sharedKey` and `ciphertext` be the
 outputs that result from performing the Encaps function for the
 hybrid KEM instance indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm` in Section 4 of
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\], using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `ek` input
 parameter.

3. If the Encaps function returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `result` be a new
 [`EncapsulatedBits`](#dfn-EncapsulatedBits) dictionary.

5. Set the
 [`sharedKey`](#dfn-EncapsulatedBits-sharedKey) attribute of `result` to
 the result of
 [creating](https://webidl.spec.whatwg.org/#arraybuffer-create) an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) containing `sharedKey`.

6. Set the
 [`ciphertext`](#dfn-EncapsulatedBits-ciphertext) attribute of `result` to
 the result of
 [creating](https://webidl.spec.whatwg.org/#arraybuffer-create) an
 [`ArrayBuffer`](https://webidl.spec.whatwg.org/#idl-ArrayBuffer) containing `ciphertext`.

7. Return `result`.

::: header-wrapper
#### 7.4.2 Decapsulate

1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

2. Let `sharedKey` be the output that results from
 performing the Decaps function for the hybrid KEM instance indicated
 by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `algorithm` in Section 4 of
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\], using the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `dk` input
 parameter, and `ciphertext` as the `ct` input
 parameter.

3. If the Decaps function returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Return `sharedKey`.

::: header-wrapper
#### 7.4.3 Get shared key length

1. Return 256.

::: header-wrapper
#### 7.4.4 Generate Key

1. If `usages` contains an entry which is not one of
 \"`encapsulateKey`\", \"`encapsulateBits`\", \"`decapsulateKey`\" or
 \"`decapsulateBits`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. Generate a hybrid KEM key pair by performing the GenerateKeyPair
 function described in Section 5.2 of
 \[[draft-irtf-cfrg-hybrid-kems-12](#bib-draft-irtf-cfrg-hybrid-kems-12 "Hybrid PQ/T Key Encapsulation Mechanisms")\] with the hybrid KEM instance indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

3. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

5. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

6. Let `publicKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the encapsulation key of the generated
 key pair.

7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `publicKey` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `publicKey` to `algorithm`.

9. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `publicKey` to true.

10. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `publicKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and
 `[ "encapsulateKey", "encapsulateBits" ]`.

11. Let `privateKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the decapsulation key of the generated
 key pair.

12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `privateKey` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `privateKey` to `algorithm`.

14. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `privateKey` to
 `extractable`.

15. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `privateKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and
 `[ "decapsulateKey", "decapsulateBits" ]`.

16. Let `result` be a new
 [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair) dictionary.

17. Set the
 [`publicKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-publicKey)
 attribute of `result` to be `publicKey`.

18. Set the
 [`privateKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-privateKey)
 attribute of `result` to be `privateKey`.

19. Return `result`.

::: header-wrapper
#### 7.4.5 Import Key

1. Let `keyData` be the key data to be imported.

2.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If `usages` contains an entry which is not
 \"`encapsulateKey`\" or \"`encapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `data` be `keyData`.

 3. If the length in bytes of `data` is not the raw
 public key length, `Nek`, for the hybrid KEM instance
 indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm` in Section 4 of
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\], then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the hybrid KEM public key
 data in `data`.

 5. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 6. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 7. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If `usages` contains an entry which is not
 \"`decapsulateKey`\" or \"`decapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `data` be `keyData`.

 3. If the length in bits of `data` is not 256 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `keyPair` be the result of performing the
 DeriveKeyPair function described in Section 5.5 of
 \[[draft-irtf-cfrg-hybrid-kems-12](#bib-draft-irtf-cfrg-hybrid-kems-12 "Hybrid PQ/T Key Encapsulation Mechanisms")\] with the hybrid KEM instance indicated
 by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using
 `data` as the `seed` input parameter.

 5. If the DeriveKeyPair function returned an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

 6. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the hybrid KEM private key
 identified by the decapsulation key of `keyPair`.

 7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 8. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 9. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 10. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`priv`](#dom-jsonwebkey-priv) field of `jwk` is
 present and if `usages` contains an entry which
 is not \"`decapsulateKey`\" or \"`decapsulateBits`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 3. If the
 [`priv`](#dom-jsonwebkey-priv) field of `jwk` is
 not present and if `usages` contains an entry
 which is not \"`encapsulateKey`\" or \"`encapsulateBits`\"
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 4. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`AKP`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 5. If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is not present, or its value does
 not identify the hybrid KEM instance indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 ::::
 :::
 Note
 :::

 The \"alg\" values registered in the [IANA JSON Web
 Signature and Encryption
 Algorithms](https://www.iana.org/assignments/jose/jose.xhtml#web-signature-encryption-algorithms){matched-text="[[[IANA-JOSE-Algorithms]]]"}
 registry for the hybrid KEM instances defined by this
 specification are `MLKEM768-P256`, `MLKEM768-X25519`, and
 `MLKEM1024-P384`. Implementations should also accept other
 values from this registry that identify a JWE algorithm
 using the same hybrid KEM instance, provided that the JWE
 algorithm\'s JWK representation is compatible with the
 representation defined here apart from the \"alg\" value.
 Examples include the values proposed in
 \[[draft-ietf-jose-hpke-pq-pqt](#bib-draft-ietf-jose-hpke-pq-pqt "JOSE HPKE PQ & PQ/T Algorithm Registrations")\], once registered.
 ::::

 6. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not equal to
 \"`enc`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\], or it does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9.

 If the [`priv`](#dom-jsonwebkey-priv) field of `jwk` is present:

 : 1. If the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` does not contain a valid base64url
 encoded 32-byte seed representing a hybrid KEM
 private key, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the hybrid
 KEM private key identified by interpreting the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` as a base64url encoded seed.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

 4. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain the base64url
 encoded public key representing the hybrid KEM
 public key corresponding to `key`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:

 : 1. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain a valid base64url
 encoded raw public key whose length is `Nek` for the
 hybrid KEM instance indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm` in
 Section 4 of
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\], then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the hybrid
 KEM public key identified by interpreting the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` as a base64url encoded public key.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

 10. Let `algorithm` be a new instance of a
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 11. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 12. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `key`.

::: header-wrapper
#### 7.4.6 Export Key

1. Let `key` be the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) to be exported.

2. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the raw octets of the key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the 32-byte seed represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Set the `kty` attribute of `jwk` to \"`AKP`\".

 4. Set the `alg` attribute of `jwk` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `keyAlgorithm`.

 5. Set the
 [`pub`](#dom-jsonwebkey-pub) attribute of `jwk`
 to the base64url encoded public key corresponding to the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 6.

 If the [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type) internal slot of `key` is \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\":
 : Set the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` to the base64url encoded 32-byte seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 7. Set the `key_ops` attribute of `jwk` to the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 8. Set the `ext` attribute of `jwk` to the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 9. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Return `result`.

::: header-wrapper
## 8. ML-DSA

::: header-wrapper
### 8.1 Description

*This section is non-normative.*

This describes using ML-DSA for signing and verification, as specified
by
\[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\].

::: header-wrapper
### 8.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm are \"`ML-DSA-44`\", \"`ML-DSA-65`\" and \"`ML-DSA-87`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------
 sign [`ContextParams`](#dfn-ContextParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 verify [`ContextParams`](#dfn-ContextParams) boolean
 generateKey None [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object

::: header-wrapper
### 8.3 [`ContextParams`] dictionary

```
WebIDL

 dictionary ContextParams : Algorithm {
 BufferSource context;
};
```

The [`context`] member represents the optional context data to
associate with the message.

The [`ContextParams`](#dfn-ContextParams) dictionary is identical
to the
[`Ed448Params`](https://wicg.github.io/webcrypto-secure-curves/#dfn-Ed448Params) dictionary of
\[[webcrypto-secure-curves](#bib-webcrypto-secure-curves "Secure Curves in the Web Cryptography API")\], and the latter may be replaced by the former when
merging this proposal.

::: header-wrapper
### 8.4 Operations

::: header-wrapper
#### 8.4.1 Sign

1. If the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is present and has a
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 greater than 255 bytes, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

3. Let `context` be the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` or the empty octet string if the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is not present.

4. Let `result` be the result of performing the ML-DSA.Sign
 signing algorithm, as specified in Section 5.2 of
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using the ML-DSA private
 key associated with `key` as `sk`,
 `message` as `M` and `context` as
 `ctx`.

5. If the ML-DSA.Sign algorithm returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Return `result`.

::: header-wrapper
#### 8.4.2 Verify

1. If the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is present and has a
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 greater than 255 bytes, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

3. Let `context` be the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` or the empty octet string if the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is not present.

4. Let `result` be the result of performing the
 ML-DSA.Verify verification algorithm, as specified in Section 5.3 of
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using the ML-DSA public
 key associated with `key` as `pk`,
 `message` as `M`, `signature` as
 `σ` and `context` as `ctx`.

5. If the ML-DSA.Verify algorithm returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Return `result`.

::: header-wrapper
#### 8.4.3 Generate Key

1. If `usages` contains an entry which is not one of
 \"`sign`\" or \"`verify`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. Generate an ML-DSA key pair, as described in Section 5.1 of
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 :::::
 :::
 Note
 :::

 :::
 In order to be able to export the seed `ξ`, it needs to be stored as
 part of the generated key material.
 :::
 :::::

3. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

5. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

6. Let `publicKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the public key of the generated key
 pair.

7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `publicKey` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `publicKey` to `algorithm`.

9. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `publicKey` to true.

10. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `publicKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and `[ "verify" ]`.

11. Let `privateKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the private key of the generated key
 pair.

12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `privateKey` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `privateKey` to `algorithm`.

14. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `privateKey` to
 `extractable`.

15. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `privateKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and `[ "sign" ]`.

16. Let `result` be a new
 [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair) dictionary.

17. Set the
 [`publicKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-publicKey)
 attribute of `result` to be `publicKey`.

18. Set the
 [`privateKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-privateKey)
 attribute of `result` to be `privateKey`.

19. Return `result`.

::: header-wrapper
#### 8.4.4 Import Key

1. Let `keyData` be the key data to be imported.

2.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `spki` be the result of running the [parse a
 subjectPublicKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-spki)
 algorithm over `keyData`.

 3. If an error occurred while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-44`\":

 : Let `expectedOid` be `id-ml-dsa-44`
 (2.16.840.1.101.3.4.3.17).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-65`\":

 : Let `expectedOid` be `id-ml-dsa-65`
 (2.16.840.1.101.3.4.3.18).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-87`\":

 : Let `expectedOid` be `id-ml-dsa-87`
 (2.16.840.1.101.3.4.3.19).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `algorithm` AlgorithmIdentifier field of `spki`
 is not equal to `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `algorithm`
 AlgorithmIdentifier field of `spki` is present,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `publicKey` be the ML-DSA public key
 identified by the `subjectPublicKey` field of
 `spki`.

 8. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents `publicKey`.

 9. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 10. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 11. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 12. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If `usages` contains an entry which is not
 \"`sign`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `privateKeyInfo` be the result of running the
 [parse a
 privateKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-privateKeyInfo)
 algorithm over `keyData`.

 3. If an error occurs while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-44`\":

 : Let `expectedOid` be `id-ml-dsa-44`
 (2.16.840.1.101.3.4.3.17).

 Let `asn1Structure` be the ASN.1
 `ML-DSA-44-PrivateKey` structure.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-65`\":

 : Let `expectedOid` be `id-ml-dsa-65`
 (2.16.840.1.101.3.4.3.18).

 Let `asn1Structure` be the ASN.1
 `ML-DSA-65-PrivateKey` structure.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`ML-DSA-87`\":

 : Let `expectedOid` be `id-ml-dsa-87`
 (2.16.840.1.101.3.4.3.19).

 Let `asn1Structure` be the ASN.1
 `ML-DSA-87-PrivateKey` structure.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `privateKeyAlgorithm` PrivateKeyAlgorithm field of
 `privateKeyInfo` is not equal to
 `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `privateKeyAlgorithm`
 PrivateKeyAlgorithmIdentifier field of
 `privateKeyInfo` is present, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `mlDsaPrivateKey` be the result of performing
 the [parse an ASN.1
 structure](https://www.w3.org/TR/webcrypto-2/#concept-parse-an-asn1-structure)
 algorithm, with `data` as the `privateKey` field
 of `privateKeyInfo`, `structure` as
 `asn1Structure`, and `exactData` set
 to true.

 8. If an error occurred while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9. If `mlDsaPrivateKey` represents an ML-DSA key in
 the `expandedKey` format, or if `mlDsaPrivateKey`
 represents an ML-DSA key in the `both` format and the `both`
 format is not supported, throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 10. If `mlDsaPrivateKey` represents an ML-DSA key in
 the `both` format, and the `seed` field does not correspond
 to the `expandedKey` field, throw a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 11. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the ML-DSA private key
 identified by `mlDsaPrivateKey`.

 12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 13. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 14. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 15. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 3. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 4. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the key data provided in
 `keyData`.

 5. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 6. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If `usages` contains an entry which is not
 \"`sign`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `data` be `keyData`.

 3. If the length in bits of `data` is not 256 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `privateKey` be the result of performing the
 ML-DSA.KeyGen_internal function described in Section 6.1 of
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\] with the parameter set indicated by
 the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using
 `data` as `ξ`.

 5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the ML-DSA private key
 identified by `privateKey`.

 6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 7. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 8. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 9. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`priv`](#dom-jsonwebkey-priv) field is present and
 `usages` contains an entry which is not
 \"`sign`\", or, if the
 [`priv`](#dom-jsonwebkey-priv) field is not present and
 `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 3. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`AKP`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is not equal to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 5. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not equal to
 \"`sig`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\], or it does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8.

 If the [`priv`](#dom-jsonwebkey-priv) field of `jwk` is present:

 : 1. If the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` does not contain a valid base64url
 encoded seed representing an ML-DSA private key,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the ML-DSA
 private key identified by interpreting the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` as a base64url encoded seed.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

 4. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain the base64url
 encoded public key representing the ML-DSA public
 key corresponding to `key`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:

 : 1. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain a valid base64url
 encoded public key representing an ML-DSA public
 key, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the ML-DSA
 public key identified by interpreting the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` as a base64url encoded public key.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

 9. Let `algorithm` be a new instance of a
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 10. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 11. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `key`.

::: header-wrapper
#### 8.4.5 Export Key

1. Let `key` be the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) to be exported.

2. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the
 `SubjectPublicKeyInfo` ASN.1 structure defined in
 \[[RFC5280](#bib-rfc5280 "Internet X.509 Public Key Infrastructure Certificate and Certificate Revocation List (CRL) Profile")\] with the following properties:

 - Set the `algorithm` field to an
 `AlgorithmIdentifier` ASN.1 type with the following
 properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-44`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-44` (2.16.840.1.101.3.4.3.17) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-65`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-65` (2.16.840.1.101.3.4.3.18) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-87`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-87` (2.16.840.1.101.3.4.3.19) OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `subjectPublicKey` field to
 `keyData`.

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the `PrivateKeyInfo`
 ASN.1 structure defined in
 \[[RFC5208](#bib-rfc5208 "Public-Key Cryptography Standards (PKCS) #8: Private-Key Information Syntax Specification Version 1.2")\] with the following properties:

 - Set the `version` field to `0`.

 - Set the `privateKeyAlgorithm` field to a
 `PrivateKeyAlgorithmIdentifier` ASN.1 type with the
 following properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-44`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-44` (2.16.840.1.101.3.4.3.17) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-65`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-65` (2.16.840.1.101.3.4.3.18) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-87`\":

 : Set the `algorithm` object identifier to
 the `id-ml-dsa-87` (2.16.840.1.101.3.4.3.19) OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `privateKey` field as follows:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-44`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-DSA-44-PrivateKey` ASN.1 type
 that represents the ML-DSA private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-65`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-DSA-65-PrivateKey` ASN.1 type
 that represents the ML-DSA private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`ML-DSA-87`\":

 : Set the `privateKey` field to the result
 of DER-encoding a `ML-DSA-87-PrivateKey` ASN.1 type
 that represents the ML-DSA private key seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` using the
 seed-only format (using a context-specific \[0\]
 primitive tag with an implicit encoding of OCTET
 STRING).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the ML-DSA public key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`raw-seed`](#dom-keyformat-raw-seed)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the `ξ` seed variable of the key
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 :::::
 :::
 Note
 :::

 :::
 The `ξ` value is the seed from which the key was
 generated or imported, as used by ML-DSA.KeyGen_internal in
 Section 6.1 of
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\].
 :::
 :::::

 3. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Set the `kty` attribute of `jwk` to \"`AKP`\".

 4. Set the `alg` attribute of `jwk` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `keyAlgorithm`.

 5. Set the
 [`pub`](#dom-jsonwebkey-pub) attribute of `jwk`
 to the base64url encoded public key corresponding to the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 6.

 If the [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type) internal slot of `key` is \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\":
 : Set the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` to the base64url encoded seed
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 7. Set the `key_ops` attribute of `jwk` to the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 8. Set the `ext` attribute of `jwk` to the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 9. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Return `result`.

::: header-wrapper
## 9. SLH-DSA

::: header-wrapper
### 9.1 Description

*This section is non-normative.*

This describes using SLH-DSA for signing and verification, as specified
by
\[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\].

::: header-wrapper
### 9.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm are \"`SLH-DSA-SHA2-128s`\", \"`SLH-DSA-SHAKE-128s`\",
\"`SLH-DSA-SHA2-128f`\", \"`SLH-DSA-SHAKE-128f`\",
\"`SLH-DSA-SHA2-192s`\", \"`SLH-DSA-SHAKE-192s`\",
\"`SLH-DSA-SHA2-192f`\", \"`SLH-DSA-SHAKE-192f`\",
\"`SLH-DSA-SHA2-256s`\", \"`SLH-DSA-SHAKE-256s`\",
\"`SLH-DSA-SHA2-256f`\" and \"`SLH-DSA-SHAKE-256f`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------
 sign [`ContextParams`](#dfn-ContextParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 verify [`ContextParams`](#dfn-ContextParams) boolean
 generateKey None [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object

::: header-wrapper
### 9.3 JSON Web Key Representation

SLH-DSA keys use the \"AKP\" (Algorithm Key Pair) key type defined in
\[[RFC9964](#bib-rfc9964 "ML-DSA for JSON Object Signing and Encryption (JOSE) and CBOR Object Signing and Encryption (COSE)")\] for JWK representation. The \"alg\" (algorithm)
parameter identifies the specific SLH-DSA parameter set. The public key
is carried in the \"pub\" parameter. If a private key is included, it is
represented using the \"priv\" parameter. When expressed in JWK, all key
parameters are base64url encoded.

::: header-wrapper
### 9.4 Operations

::: header-wrapper
#### 9.4.1 Sign

1. If the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is present and has a
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 greater than 255 bytes, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

3. Let `context` be the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` or the empty octet string if the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is not present.

4. Let `result` be the result of performing the `slh_sign`
 signing algorithm, as specified in Section 10.2.1 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using the SLH-DSA
 private key associated with `key` as `SK`,
 `message` as `M` and `context` as
 `ctx`.

5. If the `slh_sign` algorithm returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Return `result`.

::: header-wrapper
#### 9.4.2 Verify

1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

2. Let `context` be the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` or the empty octet string if the
 [`context`](#dfn-ContextParams-context) member of
 `normalizedAlgorithm` is not present.

3. Let `result` be the result of performing the `slh_verify`
 verification algorithm, as specified in Section 10.3 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, using the SLH-DSA public
 key associated with `key` as `PK`,
 `message` as `M`, `signature` as
 `SIG` and `context` as `ctx`.

4. If the `slh_verify` algorithm returned an error,
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

5. Return `result`.

::: header-wrapper
#### 9.4.3 Generate Key

1. If `usages` contains an entry which is not one of
 \"`sign`\" or \"`verify`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. Generate an SLH-DSA key pair, as described in Section 10.1 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\], with the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

3. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

5. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

6. Let `publicKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the public key of the generated key
 pair.

7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `publicKey` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `publicKey` to `algorithm`.

9. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `publicKey` to true.

10. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `publicKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and `[ "verify" ]`.

11. Let `privateKey` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the private key of the generated key
 pair.

12. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `privateKey` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `privateKey` to `algorithm`.

14. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `privateKey` to
 `extractable`.

15. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `privateKey` to be the [usage
 intersection](https://www.w3.org/TR/webcrypto-2/#concept-usage-intersection)
 of `usages` and `[ "sign" ]`.

16. Let `result` be a new
 [`CryptoKeyPair`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair) dictionary.

17. Set the
 [`publicKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-publicKey)
 attribute of `result` to be `publicKey`.

18. Set the
 [`privateKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKeyPair-privateKey)
 attribute of `result` to be `privateKey`.

19. Return `result`.

::: header-wrapper
#### 9.4.4 Import Key

1. Let `keyData` be the key data to be imported.

2.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `spki` be the result of running the [parse a
 subjectPublicKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-spki)
 algorithm over `keyData`.

 3. If an error occurred while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-128s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-128s`
 (2.16.840.1.101.3.4.3.20).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-128f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-128f`
 (2.16.840.1.101.3.4.3.21).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-192s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-192s`
 (2.16.840.1.101.3.4.3.22).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-192f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-192f`
 (2.16.840.1.101.3.4.3.23).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-256s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-256s`
 (2.16.840.1.101.3.4.3.24).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-256f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-256f`
 (2.16.840.1.101.3.4.3.25).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-128s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-128s`
 (2.16.840.1.101.3.4.3.26).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-128f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-128f`
 (2.16.840.1.101.3.4.3.27).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-192s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-192s`
 (2.16.840.1.101.3.4.3.28).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-192f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-192f`
 (2.16.840.1.101.3.4.3.29).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-256s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-256s`
 (2.16.840.1.101.3.4.3.30).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-256f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-256f`
 (2.16.840.1.101.3.4.3.31).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `algorithm` AlgorithmIdentifier field of `spki`
 is not equal to `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `algorithm`
 AlgorithmIdentifier field of `spki` is present,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `publicKey` be the SLH-DSA public key
 identified by the `subjectPublicKey` field of
 `spki`.

 8. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents `publicKey`.

 9. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 10. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 11. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 12. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If `usages` contains an entry which is not
 \"`sign`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `privateKeyInfo` be the result of running the
 [parse a
 privateKeyInfo](https://www.w3.org/TR/webcrypto-2/#concept-parse-a-privateKeyInfo)
 algorithm over `keyData`.

 3. If an error occurs while parsing, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-128s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-128s`
 (2.16.840.1.101.3.4.3.20).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-128f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-128f`
 (2.16.840.1.101.3.4.3.21).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-192s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-192s`
 (2.16.840.1.101.3.4.3.22).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-192f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-192f`
 (2.16.840.1.101.3.4.3.23).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-256s`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-256s`
 (2.16.840.1.101.3.4.3.24).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHA2-256f`\":

 : Let `expectedOid` be `id-slh-dsa-sha2-256f`
 (2.16.840.1.101.3.4.3.25).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-128s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-128s`
 (2.16.840.1.101.3.4.3.26).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-128f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-128f`
 (2.16.840.1.101.3.4.3.27).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-192s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-192s`
 (2.16.840.1.101.3.4.3.28).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-192f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-192f`
 (2.16.840.1.101.3.4.3.29).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-256s`\":

 : Let `expectedOid` be `id-slh-dsa-shake-256s`
 (2.16.840.1.101.3.4.3.30).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is \"`SLH-DSA-SHAKE-256f`\":

 : Let `expectedOid` be `id-slh-dsa-shake-256f`
 (2.16.840.1.101.3.4.3.31).

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 5. If the `algorithm` object identifier field of the
 `privateKeyAlgorithm` PrivateKeyAlgorithm field of
 `privateKeyInfo` is not equal to
 `expectedOid`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the `parameters` field of the `privateKeyAlgorithm`
 PrivateKeyAlgorithmIdentifier field of
 `privateKeyInfo` is present, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. Let `slhDsaPrivateKey` be the `privateKey` field
 of `privateKeyInfo`, containing the raw private
 key bytes as specified in Section 7 of
 \[[RFC9909](#bib-rfc9909 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Stateless Hash-Based Digital Signature Algorithm (SLH-DSA)")\].

 8. If the
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 of `slhDsaPrivateKey` is not 4 times the value of
 `n` in Table 2 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\] for the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) that represents the SLH-DSA private key
 identified by `slhDsaPrivateKey`.

 10. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\"

 11. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 12. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 13. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 3. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 4. If the
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 of `keyData` is not the public-key size
 (`pk bytes`) specified in Table 2 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\] for the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the key data provided in
 `keyData`.

 6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\"

 7. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`raw-private`](#dom-keyformat-raw-private)\":

 : 1. If `usages` contains an entry which is not
 \"`sign`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 2. If the
 [length](https://infra.spec.whatwg.org/#byte-sequence-length)
 of `keyData` is not 4 times the value of
 `n` in Table 2 of
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\] for the parameter set indicated by the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 3. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing the key data provided in
 `keyData`.

 4. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

 5. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

 6. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 attribute of `normalizedAlgorithm`.

 7. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`priv`](#dom-jsonwebkey-priv) field is present and
 `usages` contains an entry which is not
 \"`sign`\", or, if the
 [`priv`](#dom-jsonwebkey-priv) field is not present and
 `usages` contains an entry which is not
 \"`verify`\" then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

 3. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`AKP`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is not equal to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 5. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not equal to
 \"`sig`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\], or it does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8.

 If the [`priv`](#dom-jsonwebkey-priv) field of `jwk` is present:

 : 1. If the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` does not contain a valid base64url
 encoded value representing an SLH-DSA private key,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the SLH-DSA
 private key identified by interpreting the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` as a base64url encoded private key.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\".

 4. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain the base64url
 encoded public key representing the SLH-DSA public
 key corresponding to `key`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:

 : 1. If the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` does not contain a valid base64url
 encoded public key representing an SLH-DSA public
 key, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object that represents the SLH-DSA
 public key identified by interpreting the
 [`pub`](#dom-jsonwebkey-pub) attribute of
 `jwk` as a base64url encoded public key.

 3. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\".

 9. Let `algorithm` be a new instance of a
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

 10. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

 11. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `key`.

::: header-wrapper
#### 9.4.5 Export Key

1. Let `key` be the
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) to be exported.

2. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3.

 If `format` is \"[`spki`](#dom-keyformat-spki)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the
 `SubjectPublicKeyInfo` ASN.1 structure defined in
 \[[RFC5280](#bib-rfc5280 "Internet X.509 Public Key Infrastructure Certificate and Certificate Revocation List (CRL) Profile")\] with the following properties:

 - Set the `algorithm` field to an
 `AlgorithmIdentifier` ASN.1 type with the following
 properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-128s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-128s` (2.16.840.1.101.3.4.3.20)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-128f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-128f` (2.16.840.1.101.3.4.3.21)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-192s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-192s` (2.16.840.1.101.3.4.3.22)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-192f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-192f` (2.16.840.1.101.3.4.3.23)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-256s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-256s` (2.16.840.1.101.3.4.3.24)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-256f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-256f` (2.16.840.1.101.3.4.3.25)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-128s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-128s`
 (2.16.840.1.101.3.4.3.26) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-128f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-128f`
 (2.16.840.1.101.3.4.3.27) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-192s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-192s`
 (2.16.840.1.101.3.4.3.28) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-192f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-192f`
 (2.16.840.1.101.3.4.3.29) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-256s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-256s`
 (2.16.840.1.101.3.4.3.30) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-256f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-256f`
 (2.16.840.1.101.3.4.3.31) OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `subjectPublicKey` field to
 `keyData`.

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`pkcs8`](#dom-keyformat-pkcs8)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Let `data` be an instance of the `PrivateKeyInfo`
 ASN.1 structure defined in
 \[[RFC5208](#bib-rfc5208 "Public-Key Cryptography Standards (PKCS) #8: Private-Key Information Syntax Specification Version 1.2")\] with the following properties:

 - Set the `version` field to `0`.

 - Set the `privateKeyAlgorithm` field to a
 `PrivateKeyAlgorithmIdentifier` ASN.1 type with the
 following properties:

 -

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-128s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-128s` (2.16.840.1.101.3.4.3.20)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-128f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-128f` (2.16.840.1.101.3.4.3.21)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-192s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-192s` (2.16.840.1.101.3.4.3.22)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-192f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-192f` (2.16.840.1.101.3.4.3.23)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-256s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-256s` (2.16.840.1.101.3.4.3.24)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHA2-256f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-sha2-256f` (2.16.840.1.101.3.4.3.25)
 OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-128s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-128s`
 (2.16.840.1.101.3.4.3.26) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-128f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-128f`
 (2.16.840.1.101.3.4.3.27) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-192s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-192s`
 (2.16.840.1.101.3.4.3.28) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-192f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-192f`
 (2.16.840.1.101.3.4.3.29) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-256s`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-256s`
 (2.16.840.1.101.3.4.3.30) OID.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`SLH-DSA-SHAKE-256f`\":

 : Set the `algorithm` object identifier to
 the `id-slh-dsa-shake-256f`
 (2.16.840.1.101.3.4.3.31) OID.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

 - Set the `privateKey` field to the raw SLH-DSA
 private key bytes represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`, as specified in Section
 7 of
 \[[RFC9909](#bib-rfc9909 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Stateless Hash-Based Digital Signature Algorithm (SLH-DSA)")\].

 4. Let `result` be the result of DER-encoding
 `data`.

 If `format` is \"[`raw-public`](#dom-keyformat-raw-public)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`public`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-public)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the SLH-DSA public key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`raw-private`](#dom-keyformat-raw-private)\":

 : 1. If the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` is not
 \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`InvalidAccessError`](https://webidl.spec.whatwg.org/#invalidaccesserror).

 2. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the SLH-DSA private key represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 3. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 3. Set the `kty` attribute of `jwk` to \"`AKP`\".

 4. Set the `alg` attribute of `jwk` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `keyAlgorithm`.

 5. Set the
 [`pub`](#dom-jsonwebkey-pub) attribute of `jwk`
 to the base64url encoded public key corresponding to the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 6.

 If the [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type) internal slot of `key` is \"[`private`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-private)\":
 : Set the
 [`priv`](#dom-jsonwebkey-priv) attribute of
 `jwk` to the base64url encoded private key
 represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 7. Set the `key_ops` attribute of `jwk` to the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 8. Set the `ext` attribute of `jwk` to the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 9. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Return `result`.

::: header-wrapper
## 10. AES-OCB

::: header-wrapper
### 10.1 Description

*This section is non-normative.*

The \"`AES-OCB`\" algorithm identifier is used to perform authenticated
encryption and decryption using AES in OCB mode, as described in
\[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\].

::: header-wrapper
### 10.2 Registration

The [recognized algorithm
name](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm is \"`AES-OCB`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- -------------------------------------------------------------------------------------------------------------------------------------- -------------------------------------------------------------------------------------------------------
 encrypt [`AeadParams`](#dfn-AeadParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 decrypt [`AeadParams`](#dfn-AeadParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 generateKey [`AesKeyGenParams`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyGenParams) [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object
 get key length [`AesDerivedKeyParams`](https://www.w3.org/TR/webcrypto-2/#dfn-AesDerivedKeyParams) Integer

::: header-wrapper
### 10.3 [`AeadParams`] dictionary

```
WebIDL

 dictionary AeadParams : Algorithm {
 required BufferSource iv;
 BufferSource additionalData;
 [EnforceRange] octet tagLength;
};
```

The [`iv`] member
represents the initialization vector to use.

The [`additionalData`] member represents the additional authentication
data to include.

The [`tagLength`] member represents
the desired length of the authentication tag.

The [`AeadParams`](#dfn-AeadParams) dictionary is identical to
the
[`AesGcmParams`](https://www.w3.org/TR/webcrypto-2/#dfn-AesGcmParams) dictionary of
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\], and the latter may be replaced by the former when
merging this proposal.

::: header-wrapper
### 10.4 Operations

::: header-wrapper
#### 10.4.1 Encrypt

1. If the [`iv`](#dfn-AeadParams-iv) member of
 `normalizedAlgorithm` has a length greater than 15 bytes,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2.

 If the [`tagLength`](#dfn-AeadParams-tagLength) member of `normalizedAlgorithm` is not present:
 : Let `tagLength` be 128.

 If the [`tagLength`](#dfn-AeadParams-tagLength) member of `normalizedAlgorithm` is one of 64, 96 or 128:
 : Let `tagLength` be equal to the
 [`tagLength`](#dfn-AeadParams-tagLength) member of
 `normalizedAlgorithm`

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Let `additionalData` be the
 [`additionalData`](#dfn-AeadParams-additionalData) member of
 `normalizedAlgorithm` if present or the empty octet
 string otherwise.

4. Let `C` be the output that results from performing the
 OCB-ENCRYPT function described in Section 4.2 of
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\] using AES as the block cipher, using the key
 represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the
 [`iv`](#dfn-AeadParams-iv) member of `normalizedAlgorithm` as the
 `N` input parameter, `additionalData` as the
 `A` input parameter, `plaintext` as the
 `P` input parameter, and `tagLength` as the
 `TAGLEN` global parameter.

5. Return `C`.

::: header-wrapper
#### 10.4.2 Decrypt

1. If the [`iv`](#dfn-AeadParams-iv) member of
 `normalizedAlgorithm` has a length greater than 15 bytes,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2.

 If the [`tagLength`](#dfn-AeadParams-tagLength) member of `normalizedAlgorithm` is not present:
 : Let `tagLength` be 128.

 If the [`tagLength`](#dfn-AeadParams-tagLength) member of `normalizedAlgorithm` is one of 64, 96 or 128:
 : Let `tagLength` be equal to the
 [`tagLength`](#dfn-AeadParams-tagLength) member of
 `normalizedAlgorithm`

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. If `ciphertext` has a length less than
 `tagLength` bits, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `additionalData` be the
 [`additionalData`](#dfn-AeadParams-additionalData) member of
 `normalizedAlgorithm` if present or the empty octet
 string otherwise.

5. Perform the OCB-DECRYPT function described in Section 4.3 of
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\] using AES as the block cipher, using the key
 represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the
 [`iv`](#dfn-AeadParams-iv) member of `normalizedAlgorithm` as the
 `N` input parameter, `additionalData` as the
 `A` input parameter, `ciphertext` as the
 `C` input parameter, and `tagLength` as the
 `TAGLEN` global parameter.

 If the result of the algorithm is the indication of authentication failure, \"INVALID\":
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror)

 Otherwise:
 : Let `plaintext` be the output `P` of
 OCB-DECRYPT.

6. Return `plaintext`.

::: header-wrapper
#### 10.4.3 Generate Key

1. If `usages` contains an entry which is not one of
 \"`encrypt`\", \"`decrypt`\", \"`wrapKey`\" or \"`unwrapKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. If the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyGenParams-length)
 member of `normalizedAlgorithm` is not equal to one of
 128, 192 or 256, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Generate an AES key of length equal to the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyGenParams-length)
 member of `normalizedAlgorithm`.

4. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing the generated AES key.

6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

7. Let `algorithm` be a new
 [`AesKeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm).

8. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to \"`AES-OCB`\".

9. Set the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm-length)
 attribute of `algorithm` to equal the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyGenParams-length)
 member of `normalizedAlgorithm`.

10. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

11. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key` to be `extractable`.

12. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `key` to be the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

13. Return `key`.

::: header-wrapper
#### 10.4.4 Import Key

1. Let `keyData` be the key data to be imported.

2. If `usages` contains an entry which is not one of
 \"`encrypt`\", \"`decrypt`\", \"`wrapKey`\" or \"`unwrapKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

3.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `data` be `keyData`.

 2. If the length in bits of `data` is not 128, 192
 or 256 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`oct`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 3. If `jwk` does not meet the requirements of
 Section 6.4 of JSON Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\], then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `data` be the [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 obtained by decoding the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 field of `jwk`.

 5.

 If `data` has length 128 bits:
 : If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present, and is not
 \"`A128OCB`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If `data` has length 192 bits:
 : If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present, and is not
 \"`A192OCB`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If `data` has length 256 bits:
 : If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present, and is not
 \"`A256OCB`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not \"`enc`\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\] or does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing an AES key with value
 `data`.

5. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

6. Let `algorithm` be a new
 [`AesKeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm).

7. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to \"`AES-OCB`\".

8. Set the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm-length)
 attribute of `algorithm` to the length, in bits, of
 `data`.

9. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

10. Return `key`.

::: header-wrapper
#### 10.4.5 Export Key

1. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the raw octets of the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 2. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Set the `kty` attribute of `jwk` to the string
 \"`oct`\".

 3. Set the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 attribute of `jwk` to be a string containing the
 raw octets of the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`, encoded according to
 Section 6.4 of JSON Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\].

 4.

 If the [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm-length) attribute of `key` is 128:
 : Set the `alg` attribute of `jwk` to the
 string \"`A128OCB`\".

 If the [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm-length) attribute of `key` is 192:
 : Set the `alg` attribute of `jwk` to the
 string \"`A192OCB`\".

 If the [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesKeyAlgorithm-length) attribute of `key` is 256:
 : Set the `alg` attribute of `jwk` to the
 string \"`A256OCB`\".

 5. Set the `key_ops` attribute of `jwk` to equal the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 6. Set the `ext` attribute of `jwk` to equal the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 7. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `result`.

::: header-wrapper
#### 10.4.6 Get key length

1. If the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesDerivedKeyParams-length)
 member of `normalizedDerivedKeyAlgorithm` is not 128, 192
 or 256, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. Return the
 [`length`](https://www.w3.org/TR/webcrypto-2/#dfn-AesDerivedKeyParams-length)
 member of `normalizedDerivedKeyAlgorithm`.

::: header-wrapper
## 11. ChaCha20-Poly1305

::: header-wrapper
### 11.1 Description

*This section is non-normative.*

The \"`ChaCha20-Poly1305`\" algorithm identifier is used to perform
authenticated encryption and decryption using AEAD_CHACHA20_POLY1305, as
described in
\[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\].

::: header-wrapper
### 11.2 Registration

The [recognized algorithm
name](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) for
this algorithm is \"`ChaCha20-Poly1305`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------- -------------------------------------------------------------------------------------------------------
 encrypt [`AeadParams`](#dfn-AeadParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 decrypt [`AeadParams`](#dfn-AeadParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 generateKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object
 get key length None Integer

::: header-wrapper
### 11.3 Operations

::: header-wrapper
#### 11.3.1 Encrypt

1. If the [`iv`](#dfn-AeadParams-iv) member of
 `normalizedAlgorithm` does not have a length of 12 bytes,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`tagLength`](#dfn-AeadParams-tagLength) member of
 `normalizedAlgorithm` is present and is not 128, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Let `additionalData` be the
 [`additionalData`](#dfn-AeadParams-additionalData) member of
 `normalizedAlgorithm` if present or the empty octet
 string otherwise.

4. Let `ciphertext` be the output that results from
 performing the AEAD_CHACHA20_POLY1305 encryption algorithm described
 in Section 2.8 of
 \[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\], using the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the key input parameter, the
 [`iv`](#dfn-AeadParams-iv) member of `normalizedAlgorithm` as the
 nonce input parameter, `plaintext` as the plaintext input
 parameter, and `additionalData` as the additional
 authenticated data (AAD) input parameter.

5. Return `ciphertext`.

::: header-wrapper
#### 11.3.2 Decrypt

1. If the [`iv`](#dfn-AeadParams-iv) member of
 `normalizedAlgorithm` does not have a length of 12 bytes,
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`tagLength`](#dfn-AeadParams-tagLength) member of
 `normalizedAlgorithm` is present and is not 128, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. If `ciphertext` has a length less than 128 bits, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `additionalData` be the
 [`additionalData`](#dfn-AeadParams-additionalData) member of
 `normalizedAlgorithm` if present or the empty octet
 string otherwise.

5. Perform the AEAD_CHACHA20_POLY1305 decryption algorithm described in
 Section 2.8 of
 \[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\], using the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the key input parameter, the
 [`iv`](#dfn-AeadParams-iv) member of `normalizedAlgorithm` as the
 nonce input parameter, `ciphertext` as the ciphertext
 input parameter, and `additionalData` as the additional
 authenticated data (AAD) input parameter.

 If the result of the algorithm is the indication of authentication failure:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror)

 Otherwise:
 : Let `plaintext` be the resulting plaintext.

6. Return `plaintext`.

::: header-wrapper
#### 11.3.3 Generate Key

1. If `usages` contains an entry which is not one of
 \"`encrypt`\", \"`decrypt`\", \"`wrapKey`\" or \"`unwrapKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2. Generate a 256-bit key.

3. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing the generated key.

5. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

6. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

7. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to \"`ChaCha20-Poly1305`\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

9. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key` to be `extractable`.

10. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `key` to be the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

11. Return `key`.

::: header-wrapper
#### 11.3.4 Import Key

1. Let `keyData` be the key data to be imported.

2. If `usages` contains an entry which is not one of
 \"`encrypt`\", \"`decrypt`\", \"`wrapKey`\" or \"`unwrapKey`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

3.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `data` be `keyData`.

 2. If the length in bits of `data` is not 256 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`oct`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 3. If `jwk` does not meet the requirements of
 Section 6.4 of JSON Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\], then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `data` be the [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 obtained by decoding the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 field of `jwk`.

 5. If the length in bits of `data` is not 256, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present, and is not \"`C20P`\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not \"`enc`\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\] or does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 9. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing a key with value
 `data`.

5. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

6. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm).

7. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to \"`ChaCha20-Poly1305`\".

8. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

9. Return `key`.

::: header-wrapper
#### 11.3.5 Export Key

1. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `data` be a [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 containing the raw octets of the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

 2. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Set the `kty` attribute of `jwk` to the string
 \"`oct`\".

 3. Set the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 attribute of `jwk` to be a string containing the
 raw octets of the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`, encoded according to
 Section 6.4 of JSON Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\].

 4. Set the `alg` attribute of `jwk` to the string
 \"`C20P`\".

 5. Set the `key_ops` attribute of `jwk` to equal the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 6. Set the `ext` attribute of `jwk` to equal the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 7. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

3. Return `result`.

::: header-wrapper
#### 11.3.6 Get key length

1. Return 256.

::: header-wrapper
## 12. SHA-3

::: header-wrapper
### 12.1 Description

*This section is non-normative.*

This describes the SHA-3 family of hash functions, as specified by
\[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\].

::: header-wrapper
### 12.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`SHA3-256`\", \"`SHA3-384`\", and
\"`SHA3-512`\" for the respective SHA-3 algorithms.

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ---------------------------------------------------------------------------- --------------------------------------------------------------------------------
 digest None [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)

::: header-wrapper
### 12.3 Operations

::: header-wrapper
#### 12.3.1 Digest

1.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`SHA3-256`\":
 : Let `result` be the result of performing the SHA3-256
 hash function defined in Section 6.1 of
 \[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\] using the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the input message, `M`.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`SHA3-384`\":
 : Let `result` be the result of performing the SHA3-384
 hash function defined in Section 6.1 of
 \[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\] using the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the input message, `M`.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`SHA3-512`\":
 : Let `result` be the result of performing the SHA3-512
 hash function defined in Section 6.1 of
 \[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\] using the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the input message, `M`.

2. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Return the [Keccak
 encoding](#dfn-keccak-encoding) of
 `result`.

::: header-wrapper
## 13. cSHAKE

::: header-wrapper
### 13.1 Description

*This section is non-normative.*

This describes cSHAKE128 and cSHAKE256, as specified by
\[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\].

When both the
[`functionName`](#dfn-CShakeParams-functionName) and
[`customization`](#dfn-CShakeParams-customization) parameters are empty (or not provided),
cSHAKE is functionally equivalent to SHAKE as defined in Section 6.2 of
\[[FIPS-202](#bib-fips-202 "SHA-3 Standard: Permutation-Based Hash and Extendable-Output Functions")\].

Although technically possible to implement, using cSHAKE as part of
other algorithms outside
[`digest`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-digest)`()` (such as in the
[`hash`](https://www.w3.org/TR/webcrypto-2/#dfn-HmacKeyGenParams-hash)
parameter of HMAC) is unlikely to be useful and not expected to be
supported. The result of
[`supports`](#dfn-SubtleCrypto-method-supports)`()` should reflect whether
such uses are supported.

::: header-wrapper
### 13.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`cSHAKE128`\" and \"`cSHAKE256`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ----------------------------------------------------------------------------------------------------------------- --------------------------------------------------------------------------------
 digest [`CShakeParams`](#dfn-CShakeParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)

::: header-wrapper
### 13.3 [`CShakeParams`] dictionary

```
WebIDL

 dictionary CShakeParams : Algorithm {
 required [EnforceRange] unsigned long outputLength;
 BufferSource functionName;
 BufferSource customization;
};
```

The [`outputLength`] member represents the requested output length in
bits.

Byte-oriented implementations of cSHAKE may not support outputting a
non-integer number of bytes. In that case, the implementation should
throw a
[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) in the Digest operation (and return `false` from
[`supports`](#dfn-SubtleCrypto-method-supports)`()`) when
[`outputLength`](#dfn-CShakeParams-outputLength) is not a multiple of 8.

The [`functionName`] member represents the function name, used by
NIST to define functions based on cSHAKE. When used, it should only be
set to values defined by NIST.

The [`customization`] member represents the customization string. The
application selects this string to define a variant of the function.

::: header-wrapper
### 13.4 Operations

::: header-wrapper
#### 13.4.1 Digest

1. Let `outputLength` be the
 [`outputLength`](#dfn-CShakeParams-outputLength) member of
 `normalizedAlgorithm`.

2. Let `functionName` be the [Keccak
 decoding](#dfn-keccak-decoding) of the
 [`functionName`](#dfn-CShakeParams-functionName) member of
 `normalizedAlgorithm` if present, or the empty bit string
 otherwise.

3. Let `customization` be the [Keccak
 decoding](#dfn-keccak-decoding) of the
 [`customization`](#dfn-CShakeParams-customization) member of
 `normalizedAlgorithm` if present, or the empty bit string
 otherwise.

4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`cSHAKE128`\":
 : Let `result` be the result of performing the
 cSHAKE128 function defined in Section 3 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter,
 `outputLength` as the `L` input parameter,
 `functionName` as the `N` input parameter,
 and `customization` as the `S` input
 parameter.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`cSHAKE256`\":
 : Let `result` be the result of performing the
 cSHAKE256 function defined in Section 3 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter,
 `outputLength` as the `L` input parameter,
 `functionName` as the `N` input parameter,
 and `customization` as the `S` input
 parameter.

5. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Return the [Keccak
 encoding](#dfn-keccak-encoding) of
 `result`.

::: header-wrapper
## 14. TurboSHAKE

::: header-wrapper
### 14.1 Description

*This section is non-normative.*

This describes TurboSHAKE128 and TurboSHAKE256, as specified by
\[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\].

TurboSHAKE is a family of eXtendable-Output Functions (XOFs) based on a
round-reduced version of the Keccak permutation used in SHA-3, making it
roughly twice as fast as the SHAKE functions while maintaining the same
security strength.

For 128-bit collision security, TurboSHAKE128 output should be at least
256 bits. For 256-bit collision security, TurboSHAKE256 output should be
at least 512 bits. These output lengths also exceed the corresponding
preimage and second-preimage security requirements (which only require
output length equal to the targeted security level). When the output
length meets these thresholds, TurboSHAKE128 achieves NIST post-quantum
security level 2, and TurboSHAKE256 achieves level 5. See Section 7 of
\[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\].

Although technically possible to implement, using TurboSHAKE as part of
other algorithms outside
[`digest`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-digest)`()` (such as in the
[`hash`](https://www.w3.org/TR/webcrypto-2/#dfn-HmacKeyGenParams-hash)
parameter of HMAC) is unlikely to be useful and not expected to be
supported. The result of
[`supports`](#dfn-SubtleCrypto-method-supports)`()` should reflect whether
such uses are supported.

::: header-wrapper
### 14.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`TurboSHAKE128`\" and
\"`TurboSHAKE256`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------------------- --------------------------------------------------------------------------------
 digest [`TurboShakeParams`](#dfn-TurboShakeParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)

::: header-wrapper
### 14.3 [`TurboShakeParams`] dictionary

```
WebIDL

 dictionary TurboShakeParams : Algorithm {
 required [EnforceRange] unsigned long outputLength;
 [EnforceRange] octet domainSeparation;
};
```

The [`outputLength`] member represents the requested output length in
bits.

The [`domainSeparation`] member represents the domain separation byte. If
not specified, it defaults to `0x1F`. Valid values are in the range
`0x01` to `0x7F`.

Protocols that use both KangarooTwelve and TurboSHAKE should avoid using
the values `0x06`, `0x07`, and `0x0B` for domain separation, as these
are used internally by KangarooTwelve.

::: header-wrapper
### 14.4 Operations

::: header-wrapper
#### 14.4.1 Digest

1. Let `outputLength` be the
 [`outputLength`](#dfn-TurboShakeParams-outputLength) member of
 `normalizedAlgorithm`.

2. If `outputLength` is zero or is not a multiple of 8, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Let `domainSeparation` be the
 [`domainSeparation`](#dfn-TurboShakeParams-domainSeparation) member of
 `normalizedAlgorithm` if present, or `0x1F` otherwise.

4. If `domainSeparation` is less than `0x01` or greater than
 `0x7F`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

5.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`TurboSHAKE128`\":
 : Let `result` be the result of performing the
 TurboSHAKE128 function defined in Section 2 of
 \[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\] using `message` as the
 `M` input parameter, `domainSeparation` as
 the `D` input parameter, and
 `outputLength` divided by 8 as the `L`
 input parameter.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`TurboSHAKE256`\":
 : Let `result` be the result of performing the
 TurboSHAKE256 function defined in Section 2 of
 \[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\] using `message` as the
 `M` input parameter, `domainSeparation` as
 the `D` input parameter, and
 `outputLength` divided by 8 as the `L`
 input parameter.

6. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

7. Return `result`.

::: header-wrapper
## 15. KangarooTwelve

::: header-wrapper
### 15.1 Description

*This section is non-normative.*

This describes KT128 and KT256, as specified by
\[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\].

KangarooTwelve is a family of eXtendable-Output Functions (XOFs) that
applies tree hashing on top of TurboSHAKE, enabling parallel processing
of input data. KT128 uses TurboSHAKE128 internally, while KT256 uses
TurboSHAKE256.

For 128-bit collision security, KT128 output should be at least 256
bits. For 256-bit collision security, KT256 output should be at least
512 bits. These output lengths also exceed the corresponding preimage
and second-preimage security requirements (which only require output
length equal to the targeted security level). When the output length
meets these thresholds, KT128 achieves NIST post-quantum security level
2, and KT256 achieves level 5. See Section 7 of
\[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\].

Although technically possible to implement, using KangarooTwelve as part
of other algorithms outside
[`digest`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-digest)`()` (such as in the
[`hash`](https://www.w3.org/TR/webcrypto-2/#dfn-HmacKeyGenParams-hash)
parameter of HMAC) is unlikely to be useful and not expected to be
supported. The result of
[`supports`](#dfn-SubtleCrypto-method-supports)`()` should reflect whether
such uses are supported.

::: header-wrapper
### 15.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`KT128`\" and \"`KT256`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ------------------------------------------------------------------------------------------------------------------------------------------------- --------------------------------------------------------------------------------
 digest [`KangarooTwelveParams`](#dfn-KangarooTwelveParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)

::: header-wrapper
### 15.3 [`KangarooTwelveParams`] dictionary

```
WebIDL

 dictionary KangarooTwelveParams : Algorithm {
 required [EnforceRange] unsigned long outputLength;
 BufferSource customization;
};
```

The [`outputLength`] member represents the requested
output length in bits.

The [`customization`] member represents the customization
string. The application selects this string to define a variant of the
function. If not specified, it defaults to the empty string.

::: header-wrapper
### 15.4 Operations

::: header-wrapper
#### 15.4.1 Digest

1. Let `outputLength` be the
 [`outputLength`](#dfn-KangarooTwelveParams-outputLength) member of
 `normalizedAlgorithm`.

2. If `outputLength` is zero or is not a multiple of 8, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. Let `customization` be the
 [`customization`](#dfn-KangarooTwelveParams-customization) member of
 `normalizedAlgorithm` if present or the empty octet
 string otherwise.

4.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KT128`\":
 : Let `result` be the result of performing the KT128
 function defined in Section 3 of
 \[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\] using `message` as the
 `M` input parameter, `customization` as
 the `C` input parameter, and
 `outputLength` divided by 8 as the `L`
 input parameter.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KT256`\":
 : Let `result` be the result of performing the KT256
 function defined in Section 3 of
 \[[RFC9861](#bib-rfc9861 "KangarooTwelve and TurboSHAKE")\] using `message` as the
 `M` input parameter, `customization` as
 the `C` input parameter, and
 `outputLength` divided by 8 as the `L`
 input parameter.

5. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6. Return `result`.

::: header-wrapper
## 16. KMAC

::: header-wrapper
### 16.1 Description

*This section is non-normative.*

This describes KMAC128 and KMAC256, as specified by
\[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\].

::: header-wrapper
### 16.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`KMAC128`\" and \"`KMAC256`\".

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- --------------------------------------------------------------------------------------------------------------------------------- -------------------------------------------------------------------------------------------------------
 sign [`KmacParams`](#dfn-KmacParams) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 verify [`KmacParams`](#dfn-KmacParams) boolean
 generateKey [`KmacKeyGenParams`](#dfn-KmacKeyGenParams) [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 importKey [`KmacImportParams`](#dfn-KmacImportParams) [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 exportKey None object
 get key length [`KmacImportParams`](#dfn-KmacImportParams) Integer

::: header-wrapper
### 16.3 [`KmacKeyGenParams`] dictionary

```
WebIDL

 dictionary KmacKeyGenParams : Algorithm {
 [EnforceRange] unsigned long length;
};
```

The [`length`] member represents the length (in bits) of the
key to generate. If unspecified, the recommended length will be used,
which is 128 for KMAC128 and 256 for KMAC256.

Byte-oriented implementations of KMAC may not support keys with a
non-integer number of bytes. In that case, the implementation should
throw a
[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) in the Generate Key operation (and return
`false` from
[`supports`](#dfn-SubtleCrypto-method-supports)`()`) when
[`length`](#dfn-KmacKeyGenParams-length) is not a multiple of 8.

::: header-wrapper
### 16.4 [`KmacImportParams`] dictionary

```
WebIDL

 dictionary KmacImportParams : Algorithm {
 [EnforceRange] unsigned long length;
};
```

The [`length`] member represents the length (in bits) of the
key.

Byte-oriented implementations of KMAC may not support keys with a
non-integer number of bytes. In that case, the implementation should
throw a
[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) in the Import Key operation (and return `false`
from
[`supports`](#dfn-SubtleCrypto-method-supports)`()`) when
[`length`](#dfn-KmacImportParams-length) is not a multiple of 8.

Furthermore, when importing a key derived using
[`deriveKey`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-deriveKey)`()`, the least significant bits are read first (due to
the [Keccak decoding
steps](#dfn-keccak-decoding)), rather than
the most significant bits. Therefore, when deriving a key with a
non-integer number of bytes, bits will be lost.

::: header-wrapper
### 16.5 [`KmacKeyAlgorithm`] dictionary

```
WebIDL

 dictionary KmacKeyAlgorithm : KeyAlgorithm {
 required [EnforceRange] unsigned long length;
};
```

The [`length`] member represents the length (in bits) of the
key.

::: header-wrapper
### 16.6 [`KmacParams`] dictionary

```
WebIDL

 dictionary KmacParams : Algorithm {
 required [EnforceRange] unsigned long outputLength;
 BufferSource customization;
};
```

The [`outputLength`] member represents the requested output length in
bits.

Byte-oriented implementations of KMAC may not support outputting a
non-integer number of bytes. In that case, the implementation should
throw a
[`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) in the Sign and Verify operations (and return
`false` from
[`supports`](#dfn-SubtleCrypto-method-supports)`()`) when
[`outputLength`](#dfn-KmacParams-outputLength) is not a multiple of 8.

The [`customization`] member represents the customization string. The
application selects this string to define a variant of the function.

::: header-wrapper
### 16.7 Operations

::: header-wrapper
#### 16.7.1 Sign

1. Let `customization` be the [Keccak
 decoding](#dfn-keccak-decoding) of the
 [`customization`](#dfn-KmacParams-customization) member of
 `normalizedAlgorithm` if present, or the empty bit string
 otherwise.

2.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC128`\":
 : Let `mac` be the result of performing the KMAC128
 function defined in Section 4 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the raw bits of the key represented
 by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter, the
 [`outputLength`](#dfn-KmacParams-outputLength) member of
 `normalizedAlgorithm` as the `L` input
 parameter, and `customization` as the `S`
 input parameter.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC256`\":
 : Let `mac` be the result of performing the KMAC256
 function defined in Section 4 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the raw bits of the key represented
 by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter, the
 [`outputLength`](#dfn-KmacParams-outputLength) member of
 `normalizedAlgorithm` as the `L` input
 parameter, and `customization` as the `S`
 input parameter.

3. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Return the [Keccak
 encoding](#dfn-keccak-encoding) of `mac`.

::: header-wrapper
#### 16.7.2 Verify

1. Let `customization` be the [Keccak
 decoding](#dfn-keccak-decoding) of the
 [`customization`](#dfn-KmacParams-customization) member of
 `normalizedAlgorithm` if present, or the empty bit string
 otherwise.

2.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC128`\":
 : Let `mac` be the result of performing the KMAC128
 function defined in Section 4 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the raw bits of the key represented
 by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter, the
 [`outputLength`](#dfn-KmacParams-outputLength) member of
 `normalizedAlgorithm` as the `L` input
 parameter, and `customization` as the `S`
 input parameter.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC256`\":
 : Let `mac` be the result of performing the KMAC256
 function defined in Section 4 of
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\] using the raw bits of the key represented
 by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the `K` input
 parameter, the [Keccak
 decoding](#dfn-keccak-decoding) of
 `message` as the `X` input parameter, the
 [`outputLength`](#dfn-KmacParams-outputLength) member of
 `normalizedAlgorithm` as the `L` input
 parameter, and `customization` as the `S`
 input parameter.

3. If performing the operation results in an error, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. Let `computedMac` be the [Keccak
 encoding](#dfn-keccak-encoding) of `mac`.

5. Return true if `computedMac` is equal to
 `signature` and false otherwise. This comparison must be
 performed in constant-time.

::: header-wrapper
#### 16.7.3 Generate Key

1. If `usages` contains an entry which is not \"`sign`\" or
 \"`verify`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

2.

 If the [`length`](#dfn-KmacKeyGenParams-length) member of `normalizedAlgorithm` is present:
 : Let `length` be equal to the
 [`length`](#dfn-KmacKeyGenParams-length) member of
 `normalizedAlgorithm`.

 Otherwise, if the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC128`\":
 : Let `length` be 128.

 Otherwise, if the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC256`\":
 : Let `length` be 256.

3. Generate a key of length `length` bits.

4. If the key generation step fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing the generated key.

6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

7. Let `algorithm` be a new
 [`KmacKeyAlgorithm`](#dfn-KmacKeyAlgorithm).

8. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

9. Set the
 [`length`](#dfn-KmacKeyAlgorithm-length) attribute of `algorithm` to
 `length`.

10. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

11. Set the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key` to be `extractable`.

12. Set the
 [`[[usages]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-usages)
 internal slot of `key` to be the [normalized
 value](https://www.w3.org/TR/webcrypto-2/#concept-normalized-usages)
 of `usages`.

13. Return `key`.

::: header-wrapper
#### 16.7.4 Import Key

1. Let `keyData` be the key data to be imported.

2. If `usages` contains an entry which is not \"`sign`\" or
 \"`verify`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

3.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `data` be `keyData`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1.

 If `keyData` is a [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary:

 : Let `jwk` equal `keyData`.

 Otherwise:

 : [Throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 2. If the
 [`kty`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-kty)
 field of `jwk` is not \"`oct`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 3. If `jwk` does not meet the requirements of
 Section 6.4 of JSON Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\], then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 4. Let `data` be the [byte
 sequence](https://infra.spec.whatwg.org/#byte-sequence)
 obtained by decoding the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 field of `jwk`.

 5.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC128`\":
 : If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present and is not
 \"`K128`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC256`\":
 : If the
 [`alg`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-alg)
 field of `jwk` is present and is not
 \"`K256`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 6. If `usages` is non-empty and the
 [`use`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-use)
 field of `jwk` is present and is not \"`sig`\",
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 7. If the
 [`key_ops`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-key_ops)
 field of `jwk` is present, and is invalid
 according to the requirements of JSON Web Key
 \[[JWK](#bib-jwk "JSON Web Key (JWK)")\] or does not contain all of the
 specified `usages` values, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 8. If the
 [`ext`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-ext)
 field of `jwk` is present and has the value false
 and `extractable` is true, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

4. Let `length` be the length in bits of `data`.

5.

 If the [`length`](#dfn-KmacImportParams-length) member of `normalizedAlgorithm` is present:

 :

 If the [`length`](#dfn-KmacImportParams-length) member of `normalizedAlgorithm` is greater than `length`:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 If the [`length`](#dfn-KmacImportParams-length) member of `normalizedAlgorithm`, is less than or equal to `length` minus eight:
 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`DataError`](https://webidl.spec.whatwg.org/#dataerror).

 Otherwise:
 : Set `length` equal to the
 [`length`](#dfn-KmacImportParams-length) member of
 `normalizedAlgorithm`.

6. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) object representing a KMAC key with the first
 `length` bits of the [Keccak
 decoding](#dfn-keccak-decoding) of
 `data`.

7. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

8. Let `algorithm` be a new
 [`KmacKeyAlgorithm`](#dfn-KmacKeyAlgorithm).

9. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

10. Set the
 [`length`](#dfn-KmacKeyAlgorithm-length) attribute of `algorithm` to
 `length`.

11. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

12. Return `key`.

::: header-wrapper
#### 16.7.5 Export Key

1. If the underlying cryptographic key material represented by the
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` cannot be accessed, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. Let `bits` be the raw bits of the key represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key`.

3. Let `data` be the [Keccak
 encoding](#dfn-keccak-encoding) of
 `bits`.

4.

 If `format` is \"[`raw-secret`](#dom-keyformat-raw-secret)\":

 : 1. Let `result` be `data`.

 If `format` is \"[`jwk`](#dom-keyformat-jwk)\":

 : 1. Let `jwk` be a new
 [`JsonWebKey`](https://www.w3.org/TR/webcrypto-2/#dfn-JsonWebKey) dictionary.

 2. Set the `kty` attribute of `jwk` to the string
 \"`oct`\".

 3. Set the
 [`k`](https://www.w3.org/TR/webcrypto-2/#dom-jsonwebkey-k)
 attribute of `jwk` to be a string containing
 `data`, encoded according to Section 6.4 of JSON
 Web Algorithms
 \[[JWA](#bib-jwa "JSON Web Algorithms (JWA)")\].

 4. Let `keyAlgorithm` be the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key`.

 5.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`KMAC128`\":
 : Set the `alg` attribute of `jwk` to the
 string \"`K128`\".

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `keyAlgorithm` is \"`KMAC256`\":
 : Set the `alg` attribute of `jwk` to the
 string \"`K256`\".

 6. Set the `key_ops` attribute of `jwk` to equal the
 [`usages`](https://www.w3.org/TR/webcrypto-2/#dom-cryptokey-usages)
 attribute of `key`.

 7. Set the `ext` attribute of `jwk` to equal the
 [`[[extractable]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-extractable)
 internal slot of `key`.

 8. Let `result` be `jwk`.

 Otherwise:

 : [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror).

5. Return `result`.

::: header-wrapper
#### 16.7.6 Get key length

1.

 If the [`length`](#dfn-KmacImportParams-length) member of `normalizedAlgorithm` is present:
 : Let `length` be equal to the
 [`length`](#dfn-KmacImportParams-length) member of
 `normalizedAlgorithm`.

 Otherwise, if the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC128`\":
 : Let `length` be 128.

 Otherwise, if the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`KMAC256`\":
 : Let `length` be 256.

2. Return `length`.

::: header-wrapper
## 17. Argon2

::: header-wrapper
### 17.1 Description

*This section is non-normative.*

This describes the Argon2 function for password hashing and key
derivation, as defined in
\[[RFC9106](#bib-rfc9106 "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications")\].

::: header-wrapper
### 17.2 Registration

The [recognized algorithm
names](https://www.w3.org/TR/webcrypto-2/#recognized-algorithm-name) are
\"`Argon2d`\", \"`Argon2i`\", and
\"`Argon2id`\" for the respective Argon2 types.

 [Operation](https://www.w3.org/TR/webcrypto-2/#supported-operations) [Parameters](https://www.w3.org/TR/webcrypto-2/#algorithm-specific-params) [Result](https://www.w3.org/TR/webcrypto-2/#algorithm-result)
 ---------------------------------------------------------------------- ----------------------------------------------------------------------------------------------------------------- -------------------------------------------------------------------------------------------------------
 deriveBits [`Argon2Params`](#dfn-Argon2Params) [byte sequence](https://infra.spec.whatwg.org/#byte-sequence)
 importKey None [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey)
 get key length None null

::: header-wrapper
### 17.3 [`Argon2Params`] dictionary

```
WebIDL

 dictionary Argon2Params : Algorithm {
 required BufferSource nonce;
 required [EnforceRange] unsigned long parallelism;
 required [EnforceRange] unsigned long memory;
 required [EnforceRange] unsigned long passes;
 [EnforceRange] octet version;
 BufferSource secretValue;
 BufferSource associatedData;
};
```

The [`nonce`] member
represents the nonce, which is a salt for password hashing applications.

The [`parallelism`] member represents the degree of parallelism.

The [`memory`] member
represents the memory size in kibibytes. It must be at least 8 times the
degree of parallelism.

The [`passes`] member
represents the number of passes.

The [`version`] member represents
the version number. The default and currently only defined version is 19
(0x13).

The [`secretValue`] member represents the optional secret value.

The [`associatedData`] member represents the optional associated data.

For the recommended values of the parameters, see section 4 of
\[[RFC9106](#bib-rfc9106 "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications")\].

::: header-wrapper
### 17.4 Operations

::: header-wrapper
#### 17.4.1 Derive Bits

1. If `length` is null, or is less than 32 (4\*8), or is not
 a multiple of 8, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

2. If the
 [`version`](#dfn-Argon2Params-version) member of
 `normalizedAlgorithm` is present and is not 19 (0x13),
 then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

3. If the
 [`parallelism`](#dfn-Argon2Params-parallelism) member of
 `normalizedAlgorithm` is zero, or greater than 16777215
 (2\^24-1), then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

4. If the
 [`memory`](#dfn-Argon2Params-memory) member of
 `normalizedAlgorithm` is less than 8 times the
 [`parallelism`](#dfn-Argon2Params-parallelism) member of
 `normalizedAlgorithm`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

5. If the
 [`passes`](#dfn-Argon2Params-passes) member of
 `normalizedAlgorithm` is zero, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

6.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`Argon2d`\":
 : Let `type` be 0.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`Argon2i`\":
 : Let `type` be 1.

 If the [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name) member of `normalizedAlgorithm` is a case-sensitive string match for \"`Argon2id`\":
 : Let `type` be 2.

7. Let `secretValue` be the
 [`secretValue`](#dfn-Argon2Params-secretValue) member of
 `normalizedAlgorithm`, if present.

8. Let `associatedData` be the
 [`associatedData`](#dfn-Argon2Params-associatedData) member of
 `normalizedAlgorithm`, if present.

9. Let `result` be the result of performing the Argon2
 function defined in Section 3 of
 \[[RFC9106](#bib-rfc9106 "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications")\] using the password represented by
 [`[[handle]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-handle)
 internal slot of `key` as the message, `P`,
 the
 [`nonce`](#dfn-Argon2Params-nonce) attribute of
 `normalizedAlgorithm` as the nonce, `S`, the
 value of the
 [`parallelism`](#dfn-Argon2Params-parallelism) attribute of
 `normalizedAlgorithm` as the degree of parallelism,
 `p`, the value of the
 [`memory`](#dfn-Argon2Params-memory) attribute of
 `normalizedAlgorithm` as the memory size, `m`,
 the value of the
 [`passes`](#dfn-Argon2Params-passes) attribute of
 `normalizedAlgorithm` as the number of passes,
 `t`, 0x13 as the version number, `v`,
 `secretValue` (if present) as the secret value,
 `K`, `associatedData` (if present) as the
 associated data, `X`, `type` as the type,
 `y`, and `length` divided by 8 as the tag
 length, `T`.

10. If the key derivation operation fails, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 an
 [`OperationError`](https://webidl.spec.whatwg.org/#operationerror).

11. Return `result`.

::: header-wrapper
#### 17.4.2 Import key

1. Let `keyData` be the key data to be imported.

2. If `format` is not
 \"[`raw-secret`](#dom-keyformat-raw-secret)\",
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror)

3. If `usages` contains a value that is not \"`deriveKey`\"
 or \"`deriveBits`\", then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

4. If `extractable` is not `false`, then
 [throw](https://webidl.spec.whatwg.org/#dfn-throw)
 a
 [`SyntaxError`](https://webidl.spec.whatwg.org/#syntaxerror).

5. Let `key` be a new
 [`CryptoKey`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey) representing `keyData`.

6. Set the
 [`[[type]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-type)
 internal slot of `key` to
 \"[`secret`](https://www.w3.org/TR/webcrypto-2/#dom-keytype-secret)\".

7. Let `algorithm` be a new
 [`KeyAlgorithm`](https://www.w3.org/TR/webcrypto-2/#dfn-KeyAlgorithm) object.

8. Set the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-keyalgorithm-name)
 attribute of `algorithm` to the
 [`name`](https://www.w3.org/TR/webcrypto-2/#dom-algorithm-name)
 member of `normalizedAlgorithm`.

9. Set the
 [`[[algorithm]]`](https://www.w3.org/TR/webcrypto-2/#dfn-CryptoKey-slot-algorithm)
 internal slot of `key` to `algorithm`.

10. Return `key`.

::: header-wrapper
#### 17.4.3 Get key length

1. Return null.

::: header-wrapper
## 18. IANA Considerations

::: header-wrapper
### 18.1 JSON Web Signature and Encryption Algorithms Registration

This section registers the following algorithm identifiers in the [IANA
JSON Web Signature and Encryption
Algorithms](https://www.iana.org/assignments/jose/jose.xhtml#web-signature-encryption-algorithms){matched-text="[[[IANA-JOSE-Algorithms]]]"}
Registry for use with JSON Web Key.

These registrations use \"JWK\" as the only Algorithm Usage Location.
They provide stable `alg` values for the JSON Web Key representations
defined by this specification, so that Web Cryptography API
implementations can serialize and parse these keys using
[`exportKey`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-exportKey)`()` and
[`importKey`](https://www.w3.org/TR/webcrypto-2/#dfn-SubtleCrypto-method-importKey)`()` with
\"[`jwk`](#dom-keyformat-jwk)\". This specification does not define use of these
identifiers as JSON Web Signature or JSON Web Encryption algorithms.

- Algorithm Name: \"A128OCB\"
- Algorithm Description: AES OCB using 128 bit key
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\]

<!-- -->

- Algorithm Name: \"A192OCB\"
- Algorithm Description: AES OCB using 192 bit key
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\]

<!-- -->

- Algorithm Name: \"A256OCB\"
- Algorithm Description: AES OCB using 256 bit key
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[RFC7253](#bib-rfc7253 "The OCB Authenticated-Encryption Algorithm")\]

<!-- -->

- Algorithm Name: \"C20P\"
- Algorithm Description: ChaCha20-Poly1305
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\]

<!-- -->

- Algorithm Name: \"K128\"
- Algorithm Description: KMAC128
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\]

<!-- -->

- Algorithm Name: \"K256\"
- Algorithm Description: KMAC256
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[NIST-SP800-185](#bib-nist-sp800-185 "NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE, KMAC, TupleHash and ParallelHash")\]

<!-- -->

- Algorithm Name: \"ML-KEM-512\"
- Algorithm Description: ML-KEM using the ML-KEM-512 parameter set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\]

<!-- -->

- Algorithm Name: \"ML-KEM-768\"
- Algorithm Description: ML-KEM using the ML-KEM-768 parameter set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\]

<!-- -->

- Algorithm Name: \"ML-KEM-1024\"
- Algorithm Description: ML-KEM using the ML-KEM-1024 parameter set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHA2-128f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHA2-128f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHA2-192s\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHA2-192s parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHA2-192f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHA2-192f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHA2-256s\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHA2-256s parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHA2-256f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHA2-256f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHAKE-128f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHAKE-128f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHAKE-192s\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHAKE-192s parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHAKE-192f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHAKE-192f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHAKE-256s\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHAKE-256s parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"SLH-DSA-SHAKE-256f\"
- Algorithm Description: SLH-DSA using the SLH-DSA-SHAKE-256f parameter
 set
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]

<!-- -->

- Algorithm Name: \"MLKEM768-P256\"
- Algorithm Description: Hybrid KEM using ML-KEM-768 and P-256
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\],
 \[[draft-irtf-cfrg-hybrid-kems-12](#bib-draft-irtf-cfrg-hybrid-kems-12 "Hybrid PQ/T Key Encapsulation Mechanisms")\]

<!-- -->

- Algorithm Name: \"MLKEM768-X25519\"
- Algorithm Description: Hybrid KEM using ML-KEM-768 and X25519
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\],
 \[[draft-irtf-cfrg-hybrid-kems-12](#bib-draft-irtf-cfrg-hybrid-kems-12 "Hybrid PQ/T Key Encapsulation Mechanisms")\]

<!-- -->

- Algorithm Name: \"MLKEM1024-P384\"
- Algorithm Description: Hybrid KEM using ML-KEM-1024 and P-384
- Algorithm Usage Location(s): \"JWK\"
- JOSE Implementation Requirements: Optional
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]
- Algorithm Analysis Document(s):
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\],
 \[[draft-irtf-cfrg-hybrid-kems-12](#bib-draft-irtf-cfrg-hybrid-kems-12 "Hybrid PQ/T Key Encapsulation Mechanisms")\]

::: header-wrapper
### 18.2 JSON Web Key Operations

This section registers the following key operations in the IANA JSON Web
Key Operations Registry for use with JSON Web Key.

- Key Operation Value: \"encapsulateKey\"
- Key Operation Description: Encapsulate key
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]

<!-- -->

- Key Operation Value: \"encapsulateBits\"
- Key Operation Description: Encapsulate bits not to be used as a key
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]

<!-- -->

- Key Operation Value: \"decapsulateKey\"
- Key Operation Description: Decapsulate key
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]

<!-- -->

- Key Operation Value: \"decapsulateBits\"
- Key Operation Description: Decapsulate bits not to be used as a key
- Change Controller: W3C Web Application Security Working Group
- Specification Document(s): \[\[ This Document \]\]

::: header-wrapper
## 19. Adoption Guidance

*This section is non-normative.*

This specification defines many algorithms and operations. To provide
guidance to implementers and to accelerate the post-quantum transition
of the Web platform, this section recommends which algorithms and
operations to prioritize for implementation.

The
[`SubtleCrypto.supports`](#dfn-SubtleCrypto-method-supports)
method simplifies the expedited adoption of every other algorithm and
operation in this specification by enabling feature detection, graceful
fallback, and progressive enhancement.

The
[`SubtleCrypto.getPublicKey`](#dfn-SubtleCrypto-method-getPublicKey)
method is important for practical use of asymmetric algorithms defined
in this specification and
\[[webcrypto](#bib-webcrypto "Web Cryptography API Level 2")\]. It simplifies key management by enabling
applications to only store the private key without the corresponding
public key, and without having to verify that the private and public key
do indeed correspond. Furthermore, it allows library authors to accept
non-extractable private keys as input to protocols that commit the
public key value to their outputs.

In terms of algorithms, the following are considered the highest
priority for the post-quantum transition and for enabling modern
cryptographic protocols on the Web, in order of priority:

1. [ML-KEM](#ml-kem) is the primary post-quantum key encapsulation
 mechanism standardized by NIST
 \[[FIPS-203](#bib-fips-203 "Module-Lattice-Based Key-Encapsulation Mechanism Standard")\]. Combined with traditional key agreement, it
 enables hybrid post-quantum/traditional (PQ/T) key establishment as
 used in protocols like
 \[[draft-ietf-hpke-hpke](#bib-draft-ietf-hpke-hpke "Hybrid Public Key Encryption")\] and its PQ and PQ/T algorithms
 \[[draft-ietf-hpke-pq](#bib-draft-ietf-hpke-pq "Post-Quantum and Post-Quantum/Traditional Hybrid Algorithms for HPKE")\].
2. [Hybrid KEMs](#hybrid-kems) provide post-quantum/traditional KEM
 instances that combine ML-KEM with P-256, X25519, or P-384
 \[[draft-irtf-cfrg-concrete-hybrid-kems-04](#bib-draft-irtf-cfrg-concrete-hybrid-kems-04 "Concrete Hybrid PQ/T Key Encapsulation Mechanisms")\].
3. [ML-DSA](#ml-dsa) is the primary post-quantum digital signature
 algorithm standardized by NIST
 \[[FIPS-204](#bib-fips-204 "Module-Lattice-Based Digital Signature Standard")\].
4. [ChaCha20-Poly1305](#chacha20-poly1305) is a widely deployed AEAD
 cipher
 \[[RFC8439](#bib-rfc8439 "ChaCha20 and Poly1305 for IETF Protocols")\] used across many protocols (TLS, SSH,
 WireGuard, HPKE).
5. [SHA-3](#sha3) and [cSHAKE](#cshake) (specifically SHA3-256 and
 cSHAKE256) are used in many post-quantum constructions including
 ML-KEM key derivation and hybrid KEM combiners. Notably, cSHAKE256
 invoked without any customization parameters produces output
 identical to SHAKE256, making a single implementation sufficient for
 both customized (cSHAKE256) and non-customized (SHAKE256) use cases.
 However, if an implementation of cSHAKE is not available, an
 implementation of SHAKE may still prove useful, when making sure to
 throw a
 [`NotSupportedError`](https://webidl.spec.whatwg.org/#notsupportederror) (and return `false` from
 [`SubtleCrypto.supports`](#dfn-SubtleCrypto-method-supports))
 when either the
 [`functionName`](#dfn-CShakeParams-functionName) or
 [`customization`](#dfn-CShakeParams-customization) parameter is present and non-empty.
6. [Argon2](#argon2) is a memory-hard password-based key derivation
 function
 \[[RFC9106](#bib-rfc9106 "Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work Applications")\], providing improved resistance against brute
 force attacks in highly parallelized environments (such as GPUs and
 FPGAs).

[SLH-DSA](#slh-dsa) is a stateless hash-based digital signature
algorithm standardized by NIST
\[[FIPS-205](#bib-fips-205 "Stateless Hash-Based Digital Signature Standard")\]. It has seen less adoption than ML-DSA so far, but
may become useful to implement if an alternative to ML-DSA becomes
needed.

Beyond these, [AES-OCB](#aes-ocb), [TurboSHAKE](#turboshake),
[KangarooTwelve](#kangarootwelve), and [KMAC](#kmac) are all valuable
additions but are not as immediately critical for the post-quantum
transition.

::: header-wrapper
## 20. Usage Example

This example derives a key from a password using Argon2, if available,
or PBKDF2, otherwise; and then encrypts and decrypts some text with it
using AES-OCB, if available, and AES-GCM, otherwise.

[Example
1](#example-encrypt-some-data-using-a-key-derived-from-a-password)[:
Encrypt some data using a key derived from a password]

``` {aria-busy="false"}
const password = 'correct horse battery staple';
const derivationAlg =
 SubtleCrypto.supports?.('importKey', 'Argon2id') ?
 'Argon2id' :
 'PBKDF2';
const encryptionAlg =
 SubtleCrypto.supports?.('importKey', 'AES-OCB') ?
 'AES-OCB' :
 'AES-GCM';
const passwordKey = await crypto.subtle.importKey(
 derivationAlg === 'Argon2id' ? 'raw-secret' : 'raw',
 new TextEncoder().encode(password),
 derivationAlg,
 /* extractable: */ false,
 ['deriveKey']
);
const nonce = crypto.getRandomValues(new Uint8Array(16));
const derivationParams =
 derivationAlg === 'Argon2id' ?
 {
 nonce,
 parallelism: 4,
 memory: 2 ** 21,
 passes: 1
 } :
 {
 salt: nonce,
 iterations: 100_000,
 hash: 'SHA-256'
 };
const key = await crypto.subtle.deriveKey(
 {
 name: derivationAlg,
 ...derivationParams
 },
 passwordKey,
 {
 name: encryptionAlg,
 length: 256
 },
 /* extractable: */ false,
 ['encrypt', 'decrypt']
);
const plaintext = 'Hello, world!';
const iv = crypto.getRandomValues(new Uint8Array(12));
const encrypted = await crypto.subtle.encrypt(
 { name: encryptionAlg, iv },
 key,
 new TextEncoder().encode(plaintext)
);
// Store the derivation and encryption algorithm and parameters
// as well as the ciphertext (e.g. in IndexedDB or a database),
// and retrieve them later. Then, derive the key using the
// original parameters and the password. Here we immediately
// use the same key object to decrypt again.
const decrypted = new TextDecoder().decode(await crypto.subtle.decrypt(
 { name: encryptionAlg, iv },
 key,
 encrypted
));
```

::: header-wrapper
## A. Mapping between JSON Web Key / JSON Web Algorithm

*This section is non-normative.*

Refer to algorithm-specific sections for the normative requirements of
importing and exporting JWK.

::: header-wrapper
### A.1 Algorithm mappings

+-----------------------------------+-----------------------------------+
| JSON Web Key | AlgorithmIdentifier |
+===================================+===================================+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "AKP", | { name: "MLKEM768-P256" } |
| alg: "MLKEM768-P256" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "AKP", | { name: "MLKEM768-X25519" } |
| alg: "MLKEM768-X25519" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "AKP", | { name: "MLKEM1024-P384" } |
| alg: "MLKEM1024-P384" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "AES-OCB", |
| alg: "A128OCB" } | length: 128 } |
| ``` | ``` |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "AES-OCB", |
| alg: "A192OCB" } | length: 192 } |
| ``` | ``` |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "AES-OCB", |
| alg: "A256OCB" } | length: 256 } |
| ``` | ``` |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "ChaCha20-Poly1305" } |
| alg: "C20P" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "KMAC128" } |
| alg: "K128" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+
| ``` {aria-busy="false"} | ``` {aria-busy="false"} |
| { kty: "oct", | { name: "KMAC256" } |
| alg: "K256" } | ``` |
| ``` | |
+-----------------------------------+-----------------------------------+

::: header-wrapper
## B. Mapping between Algorithm and PKCS#8 PrivateKeyInfo

*This section is non-normative.*

Refer to algorithm-specific sections for the normative requirements of
importing and exporting PKCS#8 PrivateKeyInfo.

 privateKeyAlgorithm privateKey format AlgorithmIdentifier Reference
 ------------------------------------------------- ------------------------------------------- -------------------------- ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 id-ml-dsa-44 (2.16.840.1.101.3.4.3.17) ML-DSA-44-PrivateKey \"`ML-DSA-44`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-ml-dsa-65 (2.16.840.1.101.3.4.3.18) ML-DSA-65-PrivateKey \"`ML-DSA-65`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-ml-dsa-87 (2.16.840.1.101.3.4.3.19) ML-DSA-87-PrivateKey \"`ML-DSA-87`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-alg-ml-kem-512 (2.16.840.1.101.3.4.4.1) ML-KEM-512-PrivateKey \"`ML-KEM-512`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-alg-ml-kem-768 (2.16.840.1.101.3.4.4.2) ML-KEM-768-PrivateKey \"`ML-KEM-768`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-alg-ml-kem-1024 (2.16.840.1.101.3.4.4.3) ML-KEM-1024-PrivateKey \"`ML-KEM-1024`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-slh-dsa-sha2-128s (2.16.840.1.101.3.4.3.20) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-128s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-128f (2.16.840.1.101.3.4.3.21) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-128f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-192s (2.16.840.1.101.3.4.3.22) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-192s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-192f (2.16.840.1.101.3.4.3.23) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-192f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-256s (2.16.840.1.101.3.4.3.24) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-256s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-256f (2.16.840.1.101.3.4.3.25) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-256f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-128s (2.16.840.1.101.3.4.3.26) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-128s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-128f (2.16.840.1.101.3.4.3.27) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-128f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-192s (2.16.840.1.101.3.4.3.28) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-192s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-192f (2.16.840.1.101.3.4.3.29) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-192f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-256s (2.16.840.1.101.3.4.3.30) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-256s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-256f (2.16.840.1.101.3.4.3.31) Raw private key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-256f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]

::: header-wrapper
## C. Mapping between Algorithm and SubjectPublicKeyInfo

*This section is non-normative.*

Refer to algorithm-specific sections for the normative requirements of
importing and exporting SPKI.

 Algorithm OID subjectPublicKey ASN.1 structure AlgorithmIdentifier Reference
 ------------------------------------------------- ------------------------------------------ -------------------------- ---------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------
 id-ml-dsa-44 (2.16.840.1.101.3.4.3.17) Raw public key bytes (no ASN.1 wrapping) \"`ML-DSA-44`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-ml-dsa-65 (2.16.840.1.101.3.4.3.18) Raw public key bytes (no ASN.1 wrapping) \"`ML-DSA-65`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-ml-dsa-87 (2.16.840.1.101.3.4.3.19) Raw public key bytes (no ASN.1 wrapping) \"`ML-DSA-87`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9881](#bib-rfc9881 "Internet X.509 Public Key Infrastructure -- Algorithm Identifiers for the Module-Lattice-Based Digital Signature Algorithm (ML-DSA)")\]
 id-alg-ml-kem-512 (2.16.840.1.101.3.4.4.1) Raw public key bytes (no ASN.1 wrapping) \"`ML-KEM-512`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-alg-ml-kem-768 (2.16.840.1.101.3.4.4.2) Raw public key bytes (no ASN.1 wrapping) \"`ML-KEM-768`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-alg-ml-kem-1024 (2.16.840.1.101.3.4.4.3) Raw public key bytes (no ASN.1 wrapping) \"`ML-KEM-1024`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9935](#bib-rfc9935 "Internet X.509 Public Key Infrastructure - Algorithm Identifiers for the Module-Lattice-Based Key-Encapsulation Mechanism (ML-KEM)")\]
 id-slh-dsa-sha2-128s (2.16.840.1.101.3.4.3.20) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-128s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-128f (2.16.840.1.101.3.4.3.21) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-128f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-192s (2.16.840.1.101.3.4.3.22) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-192s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-192f (2.16.840.1.101.3.4.3.23) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-192f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-256s (2.16.840.1.101.3.4.3.24) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-256s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-sha2-256f (2.16.840.1.101.3.4.3.25) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHA2-256f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-128s (2.16.840.1.101.3.4.3.26) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-128s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-128f (2.16.840.1.101.3.4.3.27) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-128f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-192s (2.16.840.1.101.3.4.3.28) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-192s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-192f (2.16.840.1.101.3.4.3.29) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-192f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-256s (2.16.840.1.101.3.4.3.30) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-256s`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]
 id-slh-dsa-shake-256f (2.16.840.1.101.3.4.3.31) Raw public key bytes (no ASN.1 wrapping) \"`SLH-DSA-SHAKE-256f`\" \[[CSOR](#bib-csor "Computer Security Objects Register")\], \[[RFC9814](#bib-rfc9814 "Use of the SLH-DSA Signature Algorithm in the Cryptographic Message Syntax (CMS)")\]

::: header-wrapper
## D. Conformance

As well as sections marked as non-normative, all authoring guidelines,
diagrams, examples, and notes in this specification are non-normative.
Everything else in this specification is normative.

The key word *MUST* in this document is to be interpreted as described
in [BCP 14](https://www.rfc-editor.org/info/bcp14)
\[[RFC2119](#bib-rfc2119 "Key words for use in RFCs to Indicate Requirement Levels")\]
\[[RFC8174](#bib-rfc8174 "Ambiguity of Uppercase vs Lowercase in RFC 2119 Key Words")\] when, and only when, it appears in all capitals,
as shown here.

::: header-wrapper
## E. References

::: header-wrapper
### E.1 Normative references

\[draft-irtf-cfrg-concrete-hybrid-kems-04\]
: [Concrete Hybrid PQ/T Key Encapsulation
 Mechanisms](https://www.ietf.org/archive/id/draft-irtf-cfrg-concrete-hybrid-kems-04.html).
 IETF. July 2026. URL:
 <https://www.ietf.org/archive/id/draft-irtf-cfrg-concrete-hybrid-kems-04.html>

\[draft-irtf-cfrg-hybrid-kems-12\]
: [Hybrid PQ/T Key Encapsulation
 Mechanisms](https://www.ietf.org/archive/id/draft-irtf-cfrg-hybrid-kems-12.html).
 IETF. July 2026. URL:
 <https://www.ietf.org/archive/id/draft-irtf-cfrg-hybrid-kems-12.html>

\[FIPS-202\]
: [SHA-3 Standard: Permutation-Based Hash and Extendable-Output
 Functions](https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.202.pdf).
 NIST. August 2015. URL:
 <https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.202.pdf>

\[FIPS-203\]
: [Module-Lattice-Based Key-Encapsulation Mechanism
 Standard](https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.203.pdf).
 NIST. August 2024. URL:
 <https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.203.pdf>

\[FIPS-204\]
: [Module-Lattice-Based Digital Signature
 Standard](https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.204.pdf).
 NIST. August 2024. URL:
 <https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.204.pdf>

\[FIPS-205\]
: [Stateless Hash-Based Digital Signature
 Standard](https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.205.pdf).
 NIST. August 2024. URL:
 <https://nvlpubs.nist.gov/nistpubs/FIPS/NIST.FIPS.205.pdf>

\[html\]
: [HTML Standard](https://html.spec.whatwg.org/multipage/). Anne van
 Kesteren; Domenic Denicola; Dominic Farolino; Ian Hickson; Noam
 Rosenthal; Philip Jägenstedt; Simon Pieters. WHATWG. Living
 Standard. URL: <https://html.spec.whatwg.org/multipage/>

\[IANA-JOSE-Algorithms\]
: [IANA JSON Web Signature and Encryption
 Algorithms](https://www.iana.org/assignments/jose/jose.xhtml#web-signature-encryption-algorithms).
 IANA. URL:
 <https://www.iana.org/assignments/jose/jose.xhtml#web-signature-encryption-algorithms>

\[infra\]
: [Infra Standard](https://infra.spec.whatwg.org/). Anne van Kesteren;
 Domenic Denicola. WHATWG. Living Standard. URL:
 <https://infra.spec.whatwg.org/>

\[JWA\]
: [JSON Web Algorithms
 (JWA)](https://www.rfc-editor.org/info/rfc7518/). M. Jones. IETF.
 May 2015. Proposed Standard. URL:
 <https://www.rfc-editor.org/info/rfc7518/>

\[JWK\]
: [JSON Web Key (JWK)](https://www.rfc-editor.org/info/rfc7517/). M.
 Jones. IETF. May 2015. Proposed Standard. URL:
 <https://www.rfc-editor.org/info/rfc7517/>

\[NIST-SP800-185\]
: [NIST Special Publication 800-185: SHA-3 Derived Functions: cSHAKE,
 KMAC, TupleHash and
 ParallelHash](https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-185.pdf).
 NIST. December 2016. URL:
 <https://nvlpubs.nist.gov/nistpubs/SpecialPublications/NIST.SP.800-185.pdf>

\[RFC2119\]
: [Key words for use in RFCs to Indicate Requirement
 Levels](https://www.rfc-editor.org/info/rfc2119/). S. Bradner. IETF.
 March 1997. Best Current Practice. URL:
 <https://www.rfc-editor.org/info/rfc2119/>

\[RFC5208\]
: [Public-Key Cryptography Standards (PKCS) #8: Private-Key
 Information Syntax Specification Version
 1.2](https://www.rfc-editor.org/info/rfc5208/). B. Kaliski. IETF.
 May 2008. Informational. URL:
 <https://www.rfc-editor.org/info/rfc5208/>

\[RFC5280\]
: [Internet X.509 Public Key Infrastructure Certificate and
 Certificate Revocation List (CRL)
 Profile](https://www.rfc-editor.org/info/rfc5280/). D. Cooper; S.
 Santesson; S. Farrell; S. Boeyen; R. Housley; W. Polk. IETF.
 May 2008. Proposed Standard. URL:
 <https://www.rfc-editor.org/info/rfc5280/>

\[RFC7253\]
: [The OCB Authenticated-Encryption
 Algorithm](https://www.rfc-editor.org/info/rfc7253/). T. Krovetz; P.
 Rogaway. IETF. May 2014. Informational. URL:
 <https://www.rfc-editor.org/info/rfc7253/>

\[RFC8174\]
: [Ambiguity of Uppercase vs Lowercase in RFC 2119 Key
 Words](https://www.rfc-editor.org/info/rfc8174/). B. Leiba. IETF.
 May 2017. Best Current Practice. URL:
 <https://www.rfc-editor.org/info/rfc8174/>

\[RFC8439\]
: [ChaCha20 and Poly1305 for IETF
 Protocols](https://www.rfc-editor.org/info/rfc8439/). Y. Nir; A.
 Langley. IETF. June 2018. Informational. URL:
 <https://www.rfc-editor.org/info/rfc8439/>

\[RFC9106\]
: [Argon2 Memory-Hard Function for Password Hashing and Proof-of-Work
 Applications](https://www.rfc-editor.org/info/rfc9106/). A.
 Biryukov; D. Dinu; D. Khovratovich; S. Josefsson. IETF.
 September 2021. Informational. URL:
 <https://www.rfc-editor.org/info/rfc9106/>

\[RFC9861\]
: [KangarooTwelve and
 TurboSHAKE](https://www.rfc-editor.org/rfc/rfc9861.html). IETF.
 October 2025. URL: <https://www.rfc-editor.org/rfc/rfc9861.html>

\[RFC9909\]
: [Internet X.509 Public Key Infrastructure \-- Algorithm Identifiers
 for the Stateless Hash-Based Digital Signature Algorithm
 (SLH-DSA)](https://www.rfc-editor.org/info/rfc9909/). K. Bashiri; S.
 Fluhrer; S. Gazdag; D. Van Geest; S. Kousidis. IETF. December 2025.
 Proposed Standard. URL: <https://www.rfc-editor.org/info/rfc9909/>

\[RFC9964\]
: [ML-DSA for JSON Object Signing and Encryption (JOSE) and CBOR
 Object Signing and Encryption
 (COSE)](https://www.rfc-editor.org/info/rfc9964/). M. Prorock; O.
 Steele. IETF. May 2026. Proposed Standard. URL:
 <https://www.rfc-editor.org/info/rfc9964/>

\[webcrypto\]
: [Web Cryptography API Level 2](https://www.w3.org/TR/webcrypto-2/).
 Daniel Huigens. W3C. 16 December 2026. W3C Working Draft. URL:
 <https://www.w3.org/TR/webcrypto-2/>

\[WebIDL\]
: [Web IDL Standard](https://webidl.spec.whatwg.org/). Edgar Chen;
 Timothy Gu. WHATWG. Living Standard. URL:
 <https://webidl.spec.whatwg.org/>

::: header-wrapper
### E.2 Informative references

\[CSOR\]
: [Computer Security Objects
 Register](https://csrc.nist.gov/projects/computer-security-objects-register/algorithm-registration).
 NIST. URL:
 <https://csrc.nist.gov/projects/computer-security-objects-register/algorithm-registration>

\[draft-ietf-hpke-hpke\]
: [Hybrid Public Key
 Encryption](https://datatracker.ietf.org/doc/draft-ietf-hpke-hpke/).
 IETF. URL: <https://datatracker.ietf.org/doc/draft-ietf-hpke-hpke/>

\[draft-ietf-hpke-pq\]
: [Post-Quantum and Post-Quantum/Traditional Hybrid Algorithms for
 HPKE](https://datatracker.ietf.org/doc/draft-ietf-hpke-pq/). IETF.
 URL: <https://datatracker.ietf.org/doc/draft-ietf-hpke-pq/>

\[draft-ietf-jose-hpke-pq-pqt\]
: [JOSE HPKE PQ & PQ/T Algorithm
 Registrations](https://datatracker.ietf.org/doc/draft-ietf-jose-hpke-pq-pqt/).
 IETF. URL:
 <https://datatracker.ietf.org/doc/draft-ietf-jose-hpke-pq-pqt/>

\[RFC9814\]
: [Use of the SLH-DSA Signature Algorithm in the Cryptographic Message
 Syntax (CMS)](https://www.rfc-editor.org/info/rfc9814/). R.
 Housley; S. Fluhrer; P. Kampanakis; B. Westerbaan. IETF. July 2025.
 Proposed Standard. URL: <https://www.rfc-editor.org/info/rfc9814/>

\[RFC9881\]
: [Internet X.509 Public Key Infrastructure \-- Algorithm Identifiers
 for the Module-Lattice-Based Digital Signature Algorithm
 (ML-DSA)](https://www.rfc-editor.org/info/rfc9881/). J. Massimo; P.
 Kampanakis; S. Turner; B. E. Westerbaan. IETF. October 2025.
 Proposed Standard. URL: <https://www.rfc-editor.org/info/rfc9881/>

\[RFC9935\]
: [Internet X.509 Public Key Infrastructure - Algorithm Identifiers
 for the Module-Lattice-Based Key-Encapsulation Mechanism
 (ML-KEM)](https://www.rfc-editor.org/info/rfc9935/). S. Turner; P.
 Kampanakis; J. Massimo; B. E. Westerbaan. IETF. March 2026. Proposed
 Standard. URL: <https://www.rfc-editor.org/info/rfc9935/>

\[webcrypto-secure-curves\]
: [Secure Curves in the Web Cryptography
 API](https://wicg.github.io/webcrypto-secure-curves/). W3C. Draft
 Community Group Report. URL:
 <https://wicg.github.io/webcrypto-secure-curves/>

[[↑]{aria-hidden="true"} Back to Top](#title)

!(data:image/svg+xml;base64,PHN2ZyBjbGFzcz0icmVzcGVjLWNvcHktc3ByaXRlIiBhcmlhLWhpZGRlbj0idHJ1ZSI+PHN5bWJvbCBpZD0icmVzcGVjLWNvcHktaWNvbiIgdmlld2JveD0iMCAwIDE0IDE2Ij48cGF0aCBmaWxsLXJ1bGU9ImV2ZW5vZGQiIGQ9Ik0yIDEzaDR2MUgydi0xem01LTZIMnYxaDVWN3ptMiAzVjhsLTMgMyAzIDN2LTJoNXYtMkg5ek00LjUgOUgydjFoMi41Vjl6TTIgMTJoMi41di0xSDJ2MXptOSAxaDF2MmMtLjAyLjI4LS4xMS41Mi0uMy43LS4xOS4xOC0uNDIuMjgtLjcuM0gxYy0uNTUgMC0xLS40NS0xLTFWNGMwLS41NS40NS0xIDEtMWgzYzAtMS4xMS44OS0yIDItMiAxLjExIDAgMiAuODkgMiAyaDNjLjU1IDAgMSAuNDUgMSAxdjVoLTFWNkgxdjloMTB2LTJ6TTIgNWg4YzAtLjU1LS40NS0xLTEtMUg4Yy0uNTUgMC0xLS40NS0xLTFzLS40NS0xLTEtMS0xIC40NS0xIDEtLjQ1IDEtMSAxSDNjLS41NSAwLTEgLjQ1LTEgMXoiIC8+PC9zeW1ib2w+PHN5bWJvbCBpZD0icmVzcGVjLWNvcHktY2hlY2siIHZpZXdib3g9IjAgMCA2NCA2NCI+PHBhdGggZD0iTTU1IDE3YTMgMyAwIDAgMSAwIDRMMjYgNTBhMyAzIDAgMCAxLTQgMEw5IDM3YTMgMyAwIDEgMSA0LTRsMTEgMTEgMjctMjdhMyAzIDAgMCAxIDQgMHoiIC8+PC9zeW1ib2w+PC9zdmc+)

[Permalink](#dfn-keccak-encoding)

**Referenced in:**

- [§ 12.3.1 Digest](#ref-for-dfn-keccak-encoding-1 "§ 12.3.1 Digest")
- [§ 13.4.1 Digest](#ref-for-dfn-keccak-encoding-2 "§ 13.4.1 Digest")
- [§ 16.7.1 Sign](#ref-for-dfn-keccak-encoding-3 "§ 16.7.1 Sign")
- [§ 16.7.2 Verify](#ref-for-dfn-keccak-encoding-4 "§ 16.7.2 Verify")
- [§ 16.7.5 Export
 Key](#ref-for-dfn-keccak-encoding-5 "§ 16.7.5 Export Key")

[Permalink](#dfn-keccak-decoding)

**Referenced in:**

- [§ 12.3.1 Digest](#ref-for-dfn-keccak-decoding-1 "§ 12.3.1 Digest")
 [(2)](#ref-for-dfn-keccak-decoding-2 "Reference 2")
 [(3)](#ref-for-dfn-keccak-decoding-3 "Reference 3")
- [§ 13.4.1 Digest](#ref-for-dfn-keccak-decoding-4 "§ 13.4.1 Digest")
 [(2)](#ref-for-dfn-keccak-decoding-5 "Reference 2")
 [(3)](#ref-for-dfn-keccak-decoding-6 "Reference 3")
 [(4)](#ref-for-dfn-keccak-decoding-7 "Reference 4")
- [§ 16.4 KmacImportParams
 dictionary](#ref-for-dfn-keccak-decoding-8 "§ 16.4 KmacImportParams dictionary")
- [§ 16.7.1 Sign](#ref-for-dfn-keccak-decoding-9 "§ 16.7.1 Sign")
 [(2)](#ref-for-dfn-keccak-decoding-10 "Reference 2")
 [(3)](#ref-for-dfn-keccak-decoding-11 "Reference 3")
- [§ 16.7.2 Verify](#ref-for-dfn-keccak-decoding-12 "§ 16.7.2 Verify")
 [(2)](#ref-for-dfn-keccak-decoding-13 "Reference 2")
 [(3)](#ref-for-dfn-keccak-decoding-14 "Reference 3")
- [§ 16.7.4 Import
 Key](#ref-for-dfn-keccak-decoding-15 "§ 16.7.4 Import Key")

[Permalink](#dom-keyformat)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-raw)
[exported]

**Referenced in:**

- [§ 3.1.1 Key
 Formats](#ref-for-dom-keyformat-raw-1 "§ 3.1.1 Key Formats")
 [(2)](#ref-for-dom-keyformat-raw-2 "Reference 2")
 [(3)](#ref-for-dom-keyformat-raw-3 "Reference 3")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"raw"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-spki)
[exported]

**Referenced in:**

- [§ 6.4.5 Import
 Key](#ref-for-dom-keyformat-spki-1 "§ 6.4.5 Import Key")
- [§ 6.4.6 Export
 Key](#ref-for-dom-keyformat-spki-2 "§ 6.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-keyformat-spki-3 "§ 8.4.4 Import Key")
- [§ 8.4.5 Export
 Key](#ref-for-dom-keyformat-spki-4 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-keyformat-spki-5 "§ 9.4.4 Import Key")
- [§ 9.4.5 Export
 Key](#ref-for-dom-keyformat-spki-6 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"spki"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-pkcs8)
[exported]

**Referenced in:**

- [§ 6.4.5 Import
 Key](#ref-for-dom-keyformat-pkcs8-1 "§ 6.4.5 Import Key")
- [§ 6.4.6 Export
 Key](#ref-for-dom-keyformat-pkcs8-2 "§ 6.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-keyformat-pkcs8-3 "§ 8.4.4 Import Key")
- [§ 8.4.5 Export
 Key](#ref-for-dom-keyformat-pkcs8-4 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-keyformat-pkcs8-5 "§ 9.4.4 Import Key")
- [§ 9.4.5 Export
 Key](#ref-for-dom-keyformat-pkcs8-6 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"pkcs8"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-jwk)
[exported]

**Referenced in:**

- [§ 6.4.5 Import
 Key](#ref-for-dom-keyformat-jwk-1 "§ 6.4.5 Import Key")
- [§ 6.4.6 Export
 Key](#ref-for-dom-keyformat-jwk-2 "§ 6.4.6 Export Key")
- [§ 7.4.5 Import
 Key](#ref-for-dom-keyformat-jwk-3 "§ 7.4.5 Import Key")
- [§ 7.4.6 Export
 Key](#ref-for-dom-keyformat-jwk-4 "§ 7.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-keyformat-jwk-5 "§ 8.4.4 Import Key")
- [§ 8.4.5 Export
 Key](#ref-for-dom-keyformat-jwk-6 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-keyformat-jwk-7 "§ 9.4.4 Import Key")
- [§ 9.4.5 Export
 Key](#ref-for-dom-keyformat-jwk-8 "§ 9.4.5 Export Key")
- [§ 10.4.4 Import
 Key](#ref-for-dom-keyformat-jwk-9 "§ 10.4.4 Import Key")
- [§ 10.4.5 Export
 Key](#ref-for-dom-keyformat-jwk-10 "§ 10.4.5 Export Key")
- [§ 11.3.4 Import
 Key](#ref-for-dom-keyformat-jwk-11 "§ 11.3.4 Import Key")
- [§ 11.3.5 Export
 Key](#ref-for-dom-keyformat-jwk-12 "§ 11.3.5 Export Key")
- [§ 16.7.4 Import
 Key](#ref-for-dom-keyformat-jwk-13 "§ 16.7.4 Import Key")
- [§ 16.7.5 Export
 Key](#ref-for-dom-keyformat-jwk-14 "§ 16.7.5 Export Key")
- [§ 18.1 JSON Web Signature and Encryption Algorithms
 Registration](#ref-for-dom-keyformat-jwk-15 "§ 18.1 JSON Web Signature and Encryption Algorithms Registration")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"jwk"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-raw-public)
[exported]
[IDL](#webidl-1896181443 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.1 Key
 Formats](#ref-for-dom-keyformat-raw-public-1 "§ 3.1.1 Key Formats")
 [(2)](#ref-for-dom-keyformat-raw-public-2 "Reference 2")
- [§ 6.4.5 Import
 Key](#ref-for-dom-keyformat-raw-public-3 "§ 6.4.5 Import Key")
- [§ 6.4.6 Export
 Key](#ref-for-dom-keyformat-raw-public-4 "§ 6.4.6 Export Key")
- [§ 7.4.5 Import
 Key](#ref-for-dom-keyformat-raw-public-5 "§ 7.4.5 Import Key")
- [§ 7.4.6 Export
 Key](#ref-for-dom-keyformat-raw-public-6 "§ 7.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-keyformat-raw-public-7 "§ 8.4.4 Import Key")
- [§ 8.4.5 Export
 Key](#ref-for-dom-keyformat-raw-public-8 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-keyformat-raw-public-9 "§ 9.4.4 Import Key")
- [§ 9.4.5 Export
 Key](#ref-for-dom-keyformat-raw-public-10 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"raw-public"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-raw-private)
[exported]
[IDL](#webidl-1896181443 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.1 Key
 Formats](#ref-for-dom-keyformat-raw-private-1 "§ 3.1.1 Key Formats")
- [§ 9.4.4 Import
 Key](#ref-for-dom-keyformat-raw-private-2 "§ 9.4.4 Import Key")
- [§ 9.4.5 Export
 Key](#ref-for-dom-keyformat-raw-private-3 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"raw-private"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-raw-seed)
[exported]
[IDL](#webidl-1896181443 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.1 Key
 Formats](#ref-for-dom-keyformat-raw-seed-1 "§ 3.1.1 Key Formats")
- [§ 6.4.5 Import
 Key](#ref-for-dom-keyformat-raw-seed-2 "§ 6.4.5 Import Key")
- [§ 6.4.6 Export
 Key](#ref-for-dom-keyformat-raw-seed-3 "§ 6.4.6 Export Key")
- [§ 7.4.5 Import
 Key](#ref-for-dom-keyformat-raw-seed-4 "§ 7.4.5 Import Key")
- [§ 7.4.6 Export
 Key](#ref-for-dom-keyformat-raw-seed-5 "§ 7.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-keyformat-raw-seed-6 "§ 8.4.4 Import Key")
- [§ 8.4.5 Export
 Key](#ref-for-dom-keyformat-raw-seed-7 "§ 8.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"raw-seed"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyformat-raw-secret)
[exported]
[IDL](#webidl-1896181443 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.1 Key
 Formats](#ref-for-dom-keyformat-raw-secret-1 "§ 3.1.1 Key Formats")
 [(2)](#ref-for-dom-keyformat-raw-secret-2 "Reference 2")
 [(3)](#ref-for-dom-keyformat-raw-secret-3 "Reference 3")
- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dom-keyformat-raw-secret-4 "§ 3.2.1 The encapsulateKey method")
- [§ 3.2.3 The decapsulateKey
 method](#ref-for-dom-keyformat-raw-secret-5 "§ 3.2.3 The decapsulateKey method")
- [§ 3.2.6 The supports
 method](#ref-for-dom-keyformat-raw-secret-6 "§ 3.2.6 The supports method")
- [§ 10.4.4 Import
 Key](#ref-for-dom-keyformat-raw-secret-7 "§ 10.4.4 Import Key")
- [§ 10.4.5 Export
 Key](#ref-for-dom-keyformat-raw-secret-8 "§ 10.4.5 Export Key")
- [§ 11.3.4 Import
 Key](#ref-for-dom-keyformat-raw-secret-9 "§ 11.3.4 Import Key")
- [§ 11.3.5 Export
 Key](#ref-for-dom-keyformat-raw-secret-10 "§ 11.3.5 Export Key")
- [§ 16.7.4 Import
 Key](#ref-for-dom-keyformat-raw-secret-11 "§ 16.7.4 Import Key")
- [§ 16.7.5 Export
 Key](#ref-for-dom-keyformat-raw-secret-12 "§ 16.7.5 Export Key")
- [§ 17.4.2 Import
 key](#ref-for-dom-keyformat-raw-secret-13 "§ 17.4.2 Import key")

**Possible linking syntaxes:**

- [Copy ]`{{KeyFormat/"raw-secret"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage)
[exported]

**Referenced in:**

- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dom-keyusage-1 "§ 3. Partial SubtleCrypto interface")
 [(2)](#ref-for-dom-keyusage-2 "Reference 2")
 [(3)](#ref-for-dom-keyusage-3 "Reference 3")

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-encrypt)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"encrypt"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-decrypt)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"decrypt"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-sign)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"sign"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-verify)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"verify"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-derivekey)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"deriveKey"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-derivebits)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"deriveBits"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-wrapkey)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"wrapKey"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-unwrapkey)
[exported]

**Referenced in:**

- Not referenced in this document.

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"unwrapKey"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-encapsulatekey)
[exported]
[IDL](#webidl-712964944 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.2 Key
 Usages](#ref-for-dom-keyusage-encapsulatekey-1 "§ 3.1.2 Key Usages")

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"encapsulateKey"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-encapsulatebits)
[exported]
[IDL](#webidl-712964944 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.2 Key
 Usages](#ref-for-dom-keyusage-encapsulatebits-1 "§ 3.1.2 Key Usages")

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"encapsulateBits"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-decapsulatekey)
[exported]
[IDL](#webidl-712964944 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.2 Key
 Usages](#ref-for-dom-keyusage-decapsulatekey-1 "§ 3.1.2 Key Usages")

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"decapsulateKey"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-keyusage-decapsulatebits)
[exported]
[IDL](#webidl-712964944 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.1.2 Key
 Usages](#ref-for-dom-keyusage-decapsulatebits-1 "§ 3.1.2 Key Usages")

**Possible linking syntaxes:**

- [Copy ]`{{KeyUsage/"decapsulateBits"}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-encapsulateKey)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-encapsulateKey-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-encapsulateKey-2 "§ 3. Partial SubtleCrypto interface")
- [§ 3.1.2 Key
 Usages](#ref-for-dfn-SubtleCrypto-method-encapsulateKey-3 "§ 3.1.2 Key Usages")
- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-SubtleCrypto-method-encapsulateKey-4 "§ 3.2.1 The encapsulateKey method")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/encapsulateKey(encapsulationAlgorithm, encapsulationKey, sharedKeyAlgorithm, extractable, usages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/encapsulateKey()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy
 ]`{{SubtleCrypto/encapsulateKey(encapsulationAlgorithm, encapsulationKey, sharedKeyAlgorithm, extractable, keyUsages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/encapsulateKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-encapsulateBits)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-encapsulateBits-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-encapsulateBits-2 "§ 3. Partial SubtleCrypto interface")
- [§ 3.1.2 Key
 Usages](#ref-for-dfn-SubtleCrypto-method-encapsulateBits-3 "§ 3.1.2 Key Usages")
- [§ 3.2.2 The encapsulateBits
 method](#ref-for-dfn-SubtleCrypto-method-encapsulateBits-4 "§ 3.2.2 The encapsulateBits method")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/encapsulateBits(encapsulationAlgorithm, encapsulationKey)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/encapsulateBits()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/encapsulateBits}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-decapsulateKey)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-decapsulateKey-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-decapsulateKey-2 "§ 3. Partial SubtleCrypto interface")
- [§ 3.1.2 Key
 Usages](#ref-for-dfn-SubtleCrypto-method-decapsulateKey-3 "§ 3.1.2 Key Usages")
- [§ 3.2.3 The decapsulateKey
 method](#ref-for-dfn-SubtleCrypto-method-decapsulateKey-4 "§ 3.2.3 The decapsulateKey method")
 [(2)](#ref-for-dfn-SubtleCrypto-method-decapsulateKey-5 "Reference 2")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/decapsulateKey(decapsulationAlgorithm, decapsulationKey, ciphertext, sharedKeyAlgorithm, extractable, usages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/decapsulateKey()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy
 ]`{{SubtleCrypto/decapsulateKey(decapsulationAlgorithm, decapsulationKey, ciphertext, sharedKeyAlgorithm, extractable, keyUsages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/decapsulateKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-decapsulateBits)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-decapsulateBits-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-decapsulateBits-2 "§ 3. Partial SubtleCrypto interface")
- [§ 3.1.2 Key
 Usages](#ref-for-dfn-SubtleCrypto-method-decapsulateBits-3 "§ 3.1.2 Key Usages")
- [§ 3.2.4 The decapsulateBits
 method](#ref-for-dfn-SubtleCrypto-method-decapsulateBits-4 "§ 3.2.4 The decapsulateBits method")
 [(2)](#ref-for-dfn-SubtleCrypto-method-decapsulateBits-5 "Reference 2")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/decapsulateBits(decapsulationAlgorithm, decapsulationKey, ciphertext)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/decapsulateBits()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/decapsulateBits}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-getPublicKey)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-getPublicKey-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-getPublicKey-2 "§ 3. Partial SubtleCrypto interface")
- [§ 3.2.5 The getPublicKey
 method](#ref-for-dfn-SubtleCrypto-method-getPublicKey-3 "§ 3.2.5 The getPublicKey method")
- [§ 19. Adoption
 Guidance](#ref-for-dfn-SubtleCrypto-method-getPublicKey-4 "§ 19. Adoption Guidance")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/getPublicKey(key, usages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/getPublicKey()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy
 ]`{{SubtleCrypto/getPublicKey(key, keyUsages)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/getPublicKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-supports)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 1.
 Introduction](#ref-for-dfn-SubtleCrypto-method-supports-1 "§ 1. Introduction")
- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-supports-2 "§ 3. Partial SubtleCrypto interface")
- [§ 13.1
 Description](#ref-for-dfn-SubtleCrypto-method-supports-3 "§ 13.1 Description")
- [§ 13.3 CShakeParams
 dictionary](#ref-for-dfn-SubtleCrypto-method-supports-4 "§ 13.3 CShakeParams dictionary")
- [§ 14.1
 Description](#ref-for-dfn-SubtleCrypto-method-supports-5 "§ 14.1 Description")
- [§ 15.1
 Description](#ref-for-dfn-SubtleCrypto-method-supports-6 "§ 15.1 Description")
- [§ 16.3 KmacKeyGenParams
 dictionary](#ref-for-dfn-SubtleCrypto-method-supports-7 "§ 16.3 KmacKeyGenParams dictionary")
- [§ 16.4 KmacImportParams
 dictionary](#ref-for-dfn-SubtleCrypto-method-supports-8 "§ 16.4 KmacImportParams dictionary")
- [§ 16.6 KmacParams
 dictionary](#ref-for-dfn-SubtleCrypto-method-supports-9 "§ 16.6 KmacParams dictionary")
- [§ 19. Adoption
 Guidance](#ref-for-dfn-SubtleCrypto-method-supports-10 "§ 19. Adoption Guidance")
 [(2)](#ref-for-dfn-SubtleCrypto-method-supports-11 "Reference 2")

**Possible linking syntaxes:**

- [Copy
 ]`{{SubtleCrypto/supports(operation, algorithm, length)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/supports()}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy
 ]`{{SubtleCrypto/supports(operation, algorithm)}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)
- [Copy ]`{{SubtleCrypto/supports}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-SubtleCrypto-method-supports-additionalAlgorithm)
[exported]
[IDL](#webidl-881913304 "Jump to IDL declaration")

**Referenced in:**

- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-SubtleCrypto-method-supports-additionalAlgorithm-1 "§ 3. Partial SubtleCrypto interface")

[Permalink](#dfn-check-support-for-algorithm)

**Referenced in:**

- [§ 3.2.6 The supports
 method](#ref-for-dfn-check-support-for-algorithm-1 "§ 3.2.6 The supports method")
 [(2)](#ref-for-dfn-check-support-for-algorithm-2 "Reference 2")
 [(3)](#ref-for-dfn-check-support-for-algorithm-3 "Reference 3")
 [(4)](#ref-for-dfn-check-support-for-algorithm-4 "Reference 4")
 [(5)](#ref-for-dfn-check-support-for-algorithm-5 "Reference 5")
- [§ 3.3 Checking support for an
 algorithm](#ref-for-dfn-check-support-for-algorithm-6 "§ 3.3 Checking support for an algorithm")
 [(2)](#ref-for-dfn-check-support-for-algorithm-7 "Reference 2")

[Permalink](#dfn-check-for-unknown-algorithm-parameters)

**Referenced in:**

- [§ 3.2.6 The supports
 method](#ref-for-dfn-check-for-unknown-algorithm-parameters-1 "§ 3.2.6 The supports method")
- [§ 3.3 Checking support for an
 algorithm](#ref-for-dfn-check-for-unknown-algorithm-parameters-2 "§ 3.3 Checking support for an algorithm")
 [(2)](#ref-for-dfn-check-for-unknown-algorithm-parameters-3 "Reference 2")
 [(3)](#ref-for-dfn-check-for-unknown-algorithm-parameters-4 "Reference 3")

[Permalink](#dfn-determine-support-from-operation-steps)

**Referenced in:**

- [§ 3.2.6 The supports
 method](#ref-for-dfn-determine-support-from-operation-steps-1 "§ 3.2.6 The supports method")
 [(2)](#ref-for-dfn-determine-support-from-operation-steps-2 "Reference 2")
- [§ 3.3 Checking support for an
 algorithm](#ref-for-dfn-determine-support-from-operation-steps-3 "§ 3.3 Checking support for an algorithm")

[Permalink](#dfn-EncapsulatedKey)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-EncapsulatedKey-1 "§ 3. Partial SubtleCrypto interface")
- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-EncapsulatedKey-2 "§ 3.2.1 The encapsulateKey method")
 [(2)](#ref-for-dfn-EncapsulatedKey-3 "Reference 2")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedKey-4 "§ 4. Encapsulation dictionaries")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-EncapsulatedKey-sharedKey)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-EncapsulatedKey-sharedKey-1 "§ 3.2.1 The encapsulateKey method")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedKey-sharedKey-2 "§ 4. Encapsulation dictionaries")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedKey/sharedKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-EncapsulatedKey-ciphertext)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-EncapsulatedKey-ciphertext-1 "§ 3.2.1 The encapsulateKey method")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedKey-ciphertext-2 "§ 4. Encapsulation dictionaries")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedKey/ciphertext}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-EncapsulatedBits)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3. Partial SubtleCrypto
 interface](#ref-for-dfn-EncapsulatedBits-1 "§ 3. Partial SubtleCrypto interface")
- [§ 3.2.2 The encapsulateBits
 method](#ref-for-dfn-EncapsulatedBits-2 "§ 3.2.2 The encapsulateBits method")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedBits-3 "§ 4. Encapsulation dictionaries")
- [§ 6.2
 Registration](#ref-for-dfn-EncapsulatedBits-4 "§ 6.2 Registration")
- [§ 6.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-5 "§ 6.4.1 Encapsulate")
- [§ 7.2
 Registration](#ref-for-dfn-EncapsulatedBits-6 "§ 7.2 Registration")
- [§ 7.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-7 "§ 7.4.1 Encapsulate")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedBits}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-EncapsulatedBits-sharedKey)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-EncapsulatedBits-sharedKey-1 "§ 3.2.1 The encapsulateKey method")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedBits-sharedKey-2 "§ 4. Encapsulation dictionaries")
- [§ 6.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-sharedKey-3 "§ 6.4.1 Encapsulate")
- [§ 7.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-sharedKey-4 "§ 7.4.1 Encapsulate")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedBits/sharedKey}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-EncapsulatedBits-ciphertext)
[exported]
[IDL](#webidl-549016948 "Jump to IDL declaration")

**Referenced in:**

- [§ 3.2.1 The encapsulateKey
 method](#ref-for-dfn-EncapsulatedBits-ciphertext-1 "§ 3.2.1 The encapsulateKey method")
- [§ 4. Encapsulation
 dictionaries](#ref-for-dfn-EncapsulatedBits-ciphertext-2 "§ 4. Encapsulation dictionaries")
- [§ 6.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-ciphertext-3 "§ 6.4.1 Encapsulate")
- [§ 7.4.1
 Encapsulate](#ref-for-dfn-EncapsulatedBits-ciphertext-4 "§ 7.4.1 Encapsulate")

**Possible linking syntaxes:**

- [Copy ]`{{EncapsulatedBits/ciphertext}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-jsonwebkey-pub)
[exported]

**Referenced in:**

- [§ 6.4.5 Import
 Key](#ref-for-dom-jsonwebkey-pub-1 "§ 6.4.5 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-pub-2 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-pub-3 "Reference 3")
- [§ 6.4.6 Export
 Key](#ref-for-dom-jsonwebkey-pub-4 "§ 6.4.6 Export Key")
- [§ 7.4.5 Import
 Key](#ref-for-dom-jsonwebkey-pub-5 "§ 7.4.5 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-pub-6 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-pub-7 "Reference 3")
- [§ 7.4.6 Export
 Key](#ref-for-dom-jsonwebkey-pub-8 "§ 7.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-jsonwebkey-pub-9 "§ 8.4.4 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-pub-10 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-pub-11 "Reference 3")
- [§ 8.4.5 Export
 Key](#ref-for-dom-jsonwebkey-pub-12 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-jsonwebkey-pub-13 "§ 9.4.4 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-pub-14 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-pub-15 "Reference 3")
- [§ 9.4.5 Export
 Key](#ref-for-dom-jsonwebkey-pub-16 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{JsonWebKey/pub}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dom-jsonwebkey-priv)
[exported]

**Referenced in:**

- [§ 6.4.5 Import
 Key](#ref-for-dom-jsonwebkey-priv-1 "§ 6.4.5 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-priv-2 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-priv-3 "Reference 3")
 [(4)](#ref-for-dom-jsonwebkey-priv-4 "Reference 4")
 [(5)](#ref-for-dom-jsonwebkey-priv-5 "Reference 5")
- [§ 6.4.6 Export
 Key](#ref-for-dom-jsonwebkey-priv-6 "§ 6.4.6 Export Key")
- [§ 7.4.5 Import
 Key](#ref-for-dom-jsonwebkey-priv-7 "§ 7.4.5 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-priv-8 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-priv-9 "Reference 3")
 [(4)](#ref-for-dom-jsonwebkey-priv-10 "Reference 4")
 [(5)](#ref-for-dom-jsonwebkey-priv-11 "Reference 5")
- [§ 7.4.6 Export
 Key](#ref-for-dom-jsonwebkey-priv-12 "§ 7.4.6 Export Key")
- [§ 8.4.4 Import
 Key](#ref-for-dom-jsonwebkey-priv-13 "§ 8.4.4 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-priv-14 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-priv-15 "Reference 3")
 [(4)](#ref-for-dom-jsonwebkey-priv-16 "Reference 4")
 [(5)](#ref-for-dom-jsonwebkey-priv-17 "Reference 5")
- [§ 8.4.5 Export
 Key](#ref-for-dom-jsonwebkey-priv-18 "§ 8.4.5 Export Key")
- [§ 9.4.4 Import
 Key](#ref-for-dom-jsonwebkey-priv-19 "§ 9.4.4 Import Key")
 [(2)](#ref-for-dom-jsonwebkey-priv-20 "Reference 2")
 [(3)](#ref-for-dom-jsonwebkey-priv-21 "Reference 3")
 [(4)](#ref-for-dom-jsonwebkey-priv-22 "Reference 4")
 [(5)](#ref-for-dom-jsonwebkey-priv-23 "Reference 5")
- [§ 9.4.5 Export
 Key](#ref-for-dom-jsonwebkey-priv-24 "§ 9.4.5 Export Key")

**Possible linking syntaxes:**

- [Copy ]`{{JsonWebKey/priv}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-ContextParams)
[exported]
[IDL](#webidl-1839088126 "Jump to IDL declaration")

**Referenced in:**

- [§ 8.2
 Registration](#ref-for-dfn-ContextParams-1 "§ 8.2 Registration")
 [(2)](#ref-for-dfn-ContextParams-2 "Reference 2")
- [§ 8.3 ContextParams
 dictionary](#ref-for-dfn-ContextParams-3 "§ 8.3 ContextParams dictionary")
 [(2)](#ref-for-dfn-ContextParams-4 "Reference 2")
- [§ 9.2
 Registration](#ref-for-dfn-ContextParams-5 "§ 9.2 Registration")
 [(2)](#ref-for-dfn-ContextParams-6 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{ContextParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-ContextParams-context)
[exported]
[IDL](#webidl-1839088126 "Jump to IDL declaration")

**Referenced in:**

- [§ 8.3 ContextParams
 dictionary](#ref-for-dfn-ContextParams-context-1 "§ 8.3 ContextParams dictionary")
- [§ 8.4.1 Sign](#ref-for-dfn-ContextParams-context-2 "§ 8.4.1 Sign")
 [(2)](#ref-for-dfn-ContextParams-context-3 "Reference 2")
 [(3)](#ref-for-dfn-ContextParams-context-4 "Reference 3")
- [§ 8.4.2
 Verify](#ref-for-dfn-ContextParams-context-5 "§ 8.4.2 Verify")
 [(2)](#ref-for-dfn-ContextParams-context-6 "Reference 2")
 [(3)](#ref-for-dfn-ContextParams-context-7 "Reference 3")
- [§ 9.4.1 Sign](#ref-for-dfn-ContextParams-context-8 "§ 9.4.1 Sign")
 [(2)](#ref-for-dfn-ContextParams-context-9 "Reference 2")
 [(3)](#ref-for-dfn-ContextParams-context-10 "Reference 3")
- [§ 9.4.2
 Verify](#ref-for-dfn-ContextParams-context-11 "§ 9.4.2 Verify")
 [(2)](#ref-for-dfn-ContextParams-context-12 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{ContextParams/context}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-AeadParams)
[exported]
[IDL](#webidl-1353594407 "Jump to IDL declaration")

**Referenced in:**

- [§ 10.2 Registration](#ref-for-dfn-AeadParams-1 "§ 10.2 Registration")
 [(2)](#ref-for-dfn-AeadParams-2 "Reference 2")
- [§ 10.3 AeadParams
 dictionary](#ref-for-dfn-AeadParams-3 "§ 10.3 AeadParams dictionary")
 [(2)](#ref-for-dfn-AeadParams-4 "Reference 2")
- [§ 11.2 Registration](#ref-for-dfn-AeadParams-5 "§ 11.2 Registration")
 [(2)](#ref-for-dfn-AeadParams-6 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{AeadParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-AeadParams-iv)
[exported]
[IDL](#webidl-1353594407 "Jump to IDL declaration")

**Referenced in:**

- [§ 10.3 AeadParams
 dictionary](#ref-for-dfn-AeadParams-iv-1 "§ 10.3 AeadParams dictionary")
- [§ 10.4.1 Encrypt](#ref-for-dfn-AeadParams-iv-2 "§ 10.4.1 Encrypt")
 [(2)](#ref-for-dfn-AeadParams-iv-3 "Reference 2")
- [§ 10.4.2 Decrypt](#ref-for-dfn-AeadParams-iv-4 "§ 10.4.2 Decrypt")
 [(2)](#ref-for-dfn-AeadParams-iv-5 "Reference 2")
- [§ 11.3.1 Encrypt](#ref-for-dfn-AeadParams-iv-6 "§ 11.3.1 Encrypt")
 [(2)](#ref-for-dfn-AeadParams-iv-7 "Reference 2")
- [§ 11.3.2 Decrypt](#ref-for-dfn-AeadParams-iv-8 "§ 11.3.2 Decrypt")
 [(2)](#ref-for-dfn-AeadParams-iv-9 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{AeadParams/iv}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-AeadParams-additionalData)
[exported]
[IDL](#webidl-1353594407 "Jump to IDL declaration")

**Referenced in:**

- [§ 10.3 AeadParams
 dictionary](#ref-for-dfn-AeadParams-additionalData-1 "§ 10.3 AeadParams dictionary")
- [§ 10.4.1
 Encrypt](#ref-for-dfn-AeadParams-additionalData-2 "§ 10.4.1 Encrypt")
- [§ 10.4.2
 Decrypt](#ref-for-dfn-AeadParams-additionalData-3 "§ 10.4.2 Decrypt")
- [§ 11.3.1
 Encrypt](#ref-for-dfn-AeadParams-additionalData-4 "§ 11.3.1 Encrypt")
- [§ 11.3.2
 Decrypt](#ref-for-dfn-AeadParams-additionalData-5 "§ 11.3.2 Decrypt")

**Possible linking syntaxes:**

- [Copy ]`{{AeadParams/additionalData}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-AeadParams-tagLength)
[exported]
[IDL](#webidl-1353594407 "Jump to IDL declaration")

**Referenced in:**

- [§ 10.3 AeadParams
 dictionary](#ref-for-dfn-AeadParams-tagLength-1 "§ 10.3 AeadParams dictionary")
- [§ 10.4.1
 Encrypt](#ref-for-dfn-AeadParams-tagLength-2 "§ 10.4.1 Encrypt")
 [(2)](#ref-for-dfn-AeadParams-tagLength-3 "Reference 2")
 [(3)](#ref-for-dfn-AeadParams-tagLength-4 "Reference 3")
- [§ 10.4.2
 Decrypt](#ref-for-dfn-AeadParams-tagLength-5 "§ 10.4.2 Decrypt")
 [(2)](#ref-for-dfn-AeadParams-tagLength-6 "Reference 2")
 [(3)](#ref-for-dfn-AeadParams-tagLength-7 "Reference 3")
- [§ 11.3.1
 Encrypt](#ref-for-dfn-AeadParams-tagLength-8 "§ 11.3.1 Encrypt")
- [§ 11.3.2
 Decrypt](#ref-for-dfn-AeadParams-tagLength-9 "§ 11.3.2 Decrypt")

**Possible linking syntaxes:**

- [Copy ]`{{AeadParams/tagLength}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-CShakeParams)
[exported]
[IDL](#webidl-1714379560 "Jump to IDL declaration")

**Referenced in:**

- [§ 13.2
 Registration](#ref-for-dfn-CShakeParams-1 "§ 13.2 Registration")
- [§ 13.3 CShakeParams
 dictionary](#ref-for-dfn-CShakeParams-2 "§ 13.3 CShakeParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{CShakeParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-CShakeParams-outputLength)
[exported]
[IDL](#webidl-1714379560 "Jump to IDL declaration")

**Referenced in:**

- [§ 13.3 CShakeParams
 dictionary](#ref-for-dfn-CShakeParams-outputLength-1 "§ 13.3 CShakeParams dictionary")
 [(2)](#ref-for-dfn-CShakeParams-outputLength-2 "Reference 2")
- [§ 13.4.1
 Digest](#ref-for-dfn-CShakeParams-outputLength-3 "§ 13.4.1 Digest")

**Possible linking syntaxes:**

- [Copy ]`{{CShakeParams/outputLength}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-CShakeParams-functionName)
[exported]
[IDL](#webidl-1714379560 "Jump to IDL declaration")

**Referenced in:**

- [§ 13.1
 Description](#ref-for-dfn-CShakeParams-functionName-1 "§ 13.1 Description")
- [§ 13.3 CShakeParams
 dictionary](#ref-for-dfn-CShakeParams-functionName-2 "§ 13.3 CShakeParams dictionary")
- [§ 13.4.1
 Digest](#ref-for-dfn-CShakeParams-functionName-3 "§ 13.4.1 Digest")
- [§ 19. Adoption
 Guidance](#ref-for-dfn-CShakeParams-functionName-4 "§ 19. Adoption Guidance")

**Possible linking syntaxes:**

- [Copy ]`{{CShakeParams/functionName}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-CShakeParams-customization)
[exported]
[IDL](#webidl-1714379560 "Jump to IDL declaration")

**Referenced in:**

- [§ 13.1
 Description](#ref-for-dfn-CShakeParams-customization-1 "§ 13.1 Description")
- [§ 13.3 CShakeParams
 dictionary](#ref-for-dfn-CShakeParams-customization-2 "§ 13.3 CShakeParams dictionary")
- [§ 13.4.1
 Digest](#ref-for-dfn-CShakeParams-customization-3 "§ 13.4.1 Digest")
- [§ 19. Adoption
 Guidance](#ref-for-dfn-CShakeParams-customization-4 "§ 19. Adoption Guidance")

**Possible linking syntaxes:**

- [Copy ]`{{CShakeParams/customization}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-TurboShakeParams)
[exported]
[IDL](#webidl-356563402 "Jump to IDL declaration")

**Referenced in:**

- [§ 14.2
 Registration](#ref-for-dfn-TurboShakeParams-1 "§ 14.2 Registration")
- [§ 14.3 TurboShakeParams
 dictionary](#ref-for-dfn-TurboShakeParams-2 "§ 14.3 TurboShakeParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{TurboShakeParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-TurboShakeParams-outputLength)
[exported]
[IDL](#webidl-356563402 "Jump to IDL declaration")

**Referenced in:**

- [§ 14.3 TurboShakeParams
 dictionary](#ref-for-dfn-TurboShakeParams-outputLength-1 "§ 14.3 TurboShakeParams dictionary")
- [§ 14.4.1
 Digest](#ref-for-dfn-TurboShakeParams-outputLength-2 "§ 14.4.1 Digest")

**Possible linking syntaxes:**

- [Copy ]`{{TurboShakeParams/outputLength}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-TurboShakeParams-domainSeparation)
[exported]
[IDL](#webidl-356563402 "Jump to IDL declaration")

**Referenced in:**

- [§ 14.3 TurboShakeParams
 dictionary](#ref-for-dfn-TurboShakeParams-domainSeparation-1 "§ 14.3 TurboShakeParams dictionary")
- [§ 14.4.1
 Digest](#ref-for-dfn-TurboShakeParams-domainSeparation-2 "§ 14.4.1 Digest")

**Possible linking syntaxes:**

- [Copy
 ]`{{TurboShakeParams/domainSeparation}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KangarooTwelveParams)
[exported]
[IDL](#webidl-1024893889 "Jump to IDL declaration")

**Referenced in:**

- [§ 15.2
 Registration](#ref-for-dfn-KangarooTwelveParams-1 "§ 15.2 Registration")
- [§ 15.3 KangarooTwelveParams
 dictionary](#ref-for-dfn-KangarooTwelveParams-2 "§ 15.3 KangarooTwelveParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{KangarooTwelveParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KangarooTwelveParams-outputLength)
[exported]
[IDL](#webidl-1024893889 "Jump to IDL declaration")

**Referenced in:**

- [§ 15.3 KangarooTwelveParams
 dictionary](#ref-for-dfn-KangarooTwelveParams-outputLength-1 "§ 15.3 KangarooTwelveParams dictionary")
- [§ 15.4.1
 Digest](#ref-for-dfn-KangarooTwelveParams-outputLength-2 "§ 15.4.1 Digest")

**Possible linking syntaxes:**

- [Copy
 ]`{{KangarooTwelveParams/outputLength}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KangarooTwelveParams-customization)
[exported]
[IDL](#webidl-1024893889 "Jump to IDL declaration")

**Referenced in:**

- [§ 15.3 KangarooTwelveParams
 dictionary](#ref-for-dfn-KangarooTwelveParams-customization-1 "§ 15.3 KangarooTwelveParams dictionary")
- [§ 15.4.1
 Digest](#ref-for-dfn-KangarooTwelveParams-customization-2 "§ 15.4.1 Digest")

**Possible linking syntaxes:**

- [Copy
 ]`{{KangarooTwelveParams/customization}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacKeyGenParams)
[exported]
[IDL](#webidl-1224700284 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.2
 Registration](#ref-for-dfn-KmacKeyGenParams-1 "§ 16.2 Registration")
- [§ 16.3 KmacKeyGenParams
 dictionary](#ref-for-dfn-KmacKeyGenParams-2 "§ 16.3 KmacKeyGenParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{KmacKeyGenParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacKeyGenParams-length)
[exported]
[IDL](#webidl-1224700284 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.3 KmacKeyGenParams
 dictionary](#ref-for-dfn-KmacKeyGenParams-length-1 "§ 16.3 KmacKeyGenParams dictionary")
 [(2)](#ref-for-dfn-KmacKeyGenParams-length-2 "Reference 2")
- [§ 16.7.3 Generate
 Key](#ref-for-dfn-KmacKeyGenParams-length-3 "§ 16.7.3 Generate Key")
 [(2)](#ref-for-dfn-KmacKeyGenParams-length-4 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{KmacKeyGenParams/length}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacImportParams)
[exported]
[IDL](#webidl-745655368 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.2
 Registration](#ref-for-dfn-KmacImportParams-1 "§ 16.2 Registration")
 [(2)](#ref-for-dfn-KmacImportParams-2 "Reference 2")
- [§ 16.4 KmacImportParams
 dictionary](#ref-for-dfn-KmacImportParams-3 "§ 16.4 KmacImportParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{KmacImportParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacImportParams-length)
[exported]
[IDL](#webidl-745655368 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.4 KmacImportParams
 dictionary](#ref-for-dfn-KmacImportParams-length-1 "§ 16.4 KmacImportParams dictionary")
 [(2)](#ref-for-dfn-KmacImportParams-length-2 "Reference 2")
- [§ 16.7.4 Import
 Key](#ref-for-dfn-KmacImportParams-length-3 "§ 16.7.4 Import Key")
 [(2)](#ref-for-dfn-KmacImportParams-length-4 "Reference 2")
 [(3)](#ref-for-dfn-KmacImportParams-length-5 "Reference 3")
 [(4)](#ref-for-dfn-KmacImportParams-length-6 "Reference 4")
- [§ 16.7.6 Get key
 length](#ref-for-dfn-KmacImportParams-length-7 "§ 16.7.6 Get key length")
 [(2)](#ref-for-dfn-KmacImportParams-length-8 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{KmacImportParams/length}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacKeyAlgorithm)
[exported]
[IDL](#webidl-1367499047 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.5 KmacKeyAlgorithm
 dictionary](#ref-for-dfn-KmacKeyAlgorithm-1 "§ 16.5 KmacKeyAlgorithm dictionary")
- [§ 16.7.3 Generate
 Key](#ref-for-dfn-KmacKeyAlgorithm-2 "§ 16.7.3 Generate Key")
- [§ 16.7.4 Import
 Key](#ref-for-dfn-KmacKeyAlgorithm-3 "§ 16.7.4 Import Key")

**Possible linking syntaxes:**

- [Copy ]`{{KmacKeyAlgorithm}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacKeyAlgorithm-length)
[exported]
[IDL](#webidl-1367499047 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.5 KmacKeyAlgorithm
 dictionary](#ref-for-dfn-KmacKeyAlgorithm-length-1 "§ 16.5 KmacKeyAlgorithm dictionary")
- [§ 16.7.3 Generate
 Key](#ref-for-dfn-KmacKeyAlgorithm-length-2 "§ 16.7.3 Generate Key")
- [§ 16.7.4 Import
 Key](#ref-for-dfn-KmacKeyAlgorithm-length-3 "§ 16.7.4 Import Key")

**Possible linking syntaxes:**

- [Copy ]`{{KmacKeyAlgorithm/length}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacParams)
[exported]
[IDL](#webidl-1832520310 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.2 Registration](#ref-for-dfn-KmacParams-1 "§ 16.2 Registration")
 [(2)](#ref-for-dfn-KmacParams-2 "Reference 2")
- [§ 16.6 KmacParams
 dictionary](#ref-for-dfn-KmacParams-3 "§ 16.6 KmacParams dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{KmacParams}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacParams-outputLength)
[exported]
[IDL](#webidl-1832520310 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.6 KmacParams
 dictionary](#ref-for-dfn-KmacParams-outputLength-1 "§ 16.6 KmacParams dictionary")
 [(2)](#ref-for-dfn-KmacParams-outputLength-2 "Reference 2")
- [§ 16.7.1
 Sign](#ref-for-dfn-KmacParams-outputLength-3 "§ 16.7.1 Sign")
 [(2)](#ref-for-dfn-KmacParams-outputLength-4 "Reference 2")
- [§ 16.7.2
 Verify](#ref-for-dfn-KmacParams-outputLength-5 "§ 16.7.2 Verify")
 [(2)](#ref-for-dfn-KmacParams-outputLength-6 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{KmacParams/outputLength}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-KmacParams-customization)
[exported]
[IDL](#webidl-1832520310 "Jump to IDL declaration")

**Referenced in:**

- [§ 16.6 KmacParams
 dictionary](#ref-for-dfn-KmacParams-customization-1 "§ 16.6 KmacParams dictionary")
- [§ 16.7.1
 Sign](#ref-for-dfn-KmacParams-customization-2 "§ 16.7.1 Sign")
- [§ 16.7.2
 Verify](#ref-for-dfn-KmacParams-customization-3 "§ 16.7.2 Verify")

**Possible linking syntaxes:**

- [Copy ]`{{KmacParams/customization}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.2
 Registration](#ref-for-dfn-Argon2Params-1 "§ 17.2 Registration")
- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-2 "§ 17.3 Argon2Params dictionary")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-nonce)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-nonce-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-nonce-2 "§ 17.4.1 Derive Bits")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/nonce}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-parallelism)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-parallelism-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-parallelism-2 "§ 17.4.1 Derive Bits")
 [(2)](#ref-for-dfn-Argon2Params-parallelism-3 "Reference 2")
 [(3)](#ref-for-dfn-Argon2Params-parallelism-4 "Reference 3")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/parallelism}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-memory)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-memory-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-memory-2 "§ 17.4.1 Derive Bits")
 [(2)](#ref-for-dfn-Argon2Params-memory-3 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/memory}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-passes)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-passes-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-passes-2 "§ 17.4.1 Derive Bits")
 [(2)](#ref-for-dfn-Argon2Params-passes-3 "Reference 2")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/passes}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-version)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-version-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-version-2 "§ 17.4.1 Derive Bits")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/version}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-secretValue)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-secretValue-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-secretValue-2 "§ 17.4.1 Derive Bits")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/secretValue}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

[Permalink](#dfn-Argon2Params-associatedData)
[exported]
[IDL](#webidl-1006558199 "Jump to IDL declaration")

**Referenced in:**

- [§ 17.3 Argon2Params
 dictionary](#ref-for-dfn-Argon2Params-associatedData-1 "§ 17.3 Argon2Params dictionary")
- [§ 17.4.1 Derive
 Bits](#ref-for-dfn-Argon2Params-associatedData-2 "§ 17.4.1 Derive Bits")

**Possible linking syntaxes:**

- [Copy ]`{{Argon2Params/associatedData}}`
 !(data:image/svg+xml;base64,PHN2ZyBhcmlhLWhpZGRlbj0idHJ1ZSIgdmlld2JveD0iMCAwIDE0IDE2Ij4KICAgICAgPHVzZSBocmVmPSIjcmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIC8+CiAgICA8L3N2Zz4=)

!(data:image/svg+xml;base64,PHN2ZyBjbGFzcz0icmVzcGVjLXZpc3VhbGx5LWhpZGRlbiIgYXJpYS1oaWRkZW49InRydWUiPgogICAgPHN5bWJvbCBpZD0icmVzcGVjLWRmbi1wYW5lbC1jb3B5LWljb24iIHZpZXdib3g9IjAgMCAxNCAxNiI+CiAgICAgIDxwYXRoIGZpbGwtcnVsZT0iZXZlbm9kZCIgZD0iTTIgMTNoNHYxSDJ2LTF6bTUtNkgydjFoNVY3em0yIDNWOGwtMyAzIDMgM3YtMmg1di0ySDl6TTQuNSA5SDJ2MWgyLjVWOXpNMiAxMmgyLjV2LTFIMnYxem05IDFoMXYyYy0uMDIuMjgtLjExLjUyLS4zLjctLjE5LjE4LS40Mi4yOC0uNy4zSDFjLS41NSAwLTEtLjQ1LTEtMVY0YzAtLjU1LjQ1LTEgMS0xaDNjMC0xLjExLjg5LTIgMi0yIDEuMTEgMCAyIC44OSAyIDJoM2MuNTUgMCAxIC40NSAxIDF2NWgtMVY2SDF2OWgxMHYtMnpNMiA1aDhjMC0uNTUtLjQ1LTEtMS0xSDhjLS41NSAwLTEtLjQ1LTEtMXMtLjQ1LTEtMS0xLTEgLjQ1LTEgMS0uNDUgMS0xIDFIM2MtLjU1IDAtMSAuNDUtMSAxeiIgLz4KICAgIDwvc3ltYm9sPgogIDwvc3ZnPg==)
