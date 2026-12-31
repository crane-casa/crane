//! What a DOM search of one text last found, kept with the text's parse (GitHub #2354): a page that asks the same again with nothing changed
//! between is given it. Which document and which version it is of is dom.selector_matching's to say; here are the words and who frees them.
//!
//! IT HOLDS NO NODE. An address in it is read only while the document's version is the one that it was found at, and an element of the
//! document is not freed before the version moved (dom.refcount DocumentCounts.version). After that it is an array of numbers.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const hot = invariant.hot;

/// An array of addresses that is written once and then shared: by the lists that a page was given of one search, and by the answer that is
/// remembered. Its first word is the count of those and its length; a holder has the address behind that. On its document's thread alone.
pub const Shared = struct {
    const Head = packed struct(u64) { holders: u32, words: u32 };

    /// The words before the first address, which whoever fills an array leaves free.
    pub const head_words = 1;

    fn head(addresses: [*]usize) callconv(hot) *Head {
        return @ptrCast(addresses - head_words);
    }

    /// `words`, all of an allocation whose first `head_words` are free, with one holder.
    pub fn begin(words: []usize) [*]usize {
        const addresses = words.ptr + head_words;
        head(addresses).* = .{ .holders = 1, .words = @intCast(words.len) };
        return addresses;
    }

    /// The words that the array takes.
    pub fn wordsOf(addresses: [*]usize) usize {
        return head(addresses).words;
    }

    /// One holder more.
    pub fn hold(addresses: [*]usize) void {
        head(addresses).holders += 1;
    }

    /// One holder less: the last one frees it.
    pub fn letGo(addresses: [*]usize, allocator: Allocator) void {
        const its = head(addresses);
        its.holders -= 1;
        if (its.holders == 0) allocator.free((addresses - head_words)[0..its.words]);
    }
};

pub const Answer = struct {
    /// The version and the mode of the document that it is of, as the asker writes them; 0 for no answer.
    stamp: u64 = 0,
    /// The address of the node that was asked.
    scope: usize = 0,
    /// How many were found.
    len: u32 = 0,
    /// All that there are, which a querySelectorAll() asked for, and not the first alone.
    whole: bool = false,
    found: extern union { few: [most_few]usize, shared: [*]usize } = .{ .few = @splat(0) },

    /// So many stand in the answer itself, and more in an array.
    pub const most_few = 2;

    pub fn isShared(self: *const Answer) bool {
        return self.len > most_few;
    }

    /// The addresses that were found, in tree order.
    pub fn addresses(self: *const Answer) []const usize {
        return if (self.isShared()) self.found.shared[0..self.len] else self.found.few[0..self.len];
    }
};
