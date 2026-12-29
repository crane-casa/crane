//! WebIDL dictionary: StorageUsageDetails
//!
//! This file is AUTO-GENERATED. Do not edit manually.

const runtime = @import("runtime");

pub const StorageUsageDetails = struct {
    /// A WebIDL dictionary (the binding's dictionary rules read this marker).
    pub const webidl_dictionary = true;
    caches: ?u64 = null,
    indexedDB: ?u64 = null,
    serviceWorkerRegistrations: ?u64 = null,
};
