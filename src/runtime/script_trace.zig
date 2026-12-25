//! Where a script made an exception: the calls that led to it, as the engine recorded them (GitHub #928).
//!
//! The engine makes one and COUNTS it, and as many exceptions hold it as were made by the same calls. What it says is the engine's to read
//! (a DOMException's `stack`; engines/v8 v8_wrapper.cpp, "WHERE A SCRIPT MADE AN EXCEPTION"): names of functions and places in scripts, and
//! no object of a page's.

/// The engine's memory, of which this is the beginning. On the agent's thread.
pub const ScriptTrace = extern struct {
    holders: u32,
    end: *const fn (trace: *ScriptTrace) callconv(.c) void,

    /// One holder less. The last ends it, whether its engine is there or not.
    pub inline fn release(self: *ScriptTrace) void {
        self.holders -= 1;
        if (self.holders == 0) self.end(self);
    }
};
