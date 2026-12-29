//! The seeds that V8 asks for (v8_wrapper.cpp craneEntropySource): eight bytes
//! of the platform's randomness for each random number generator that it makes
//! for itself, some ten in each isolate - the places of its pointer tables, its
//! identity hashes, each context's Math.random.
//!
//! Without an answer V8 on Linux opens /dev/urandom, reads a page of it through
//! a buffered file for the eight bytes that it wants, and closes it again
//! (base/utils/random-number-generator.cc). Chromium answers as this does
//! (gin/v8_initializer.cc GenerateEntropy, base::RandBytes).

const platform = @import("platform");

export fn crane_Entropy_fill(bytes: [*]u8, length: usize) void {
    platform.fillRandom(bytes[0..length]);
}
