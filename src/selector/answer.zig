//! What a DOM search of one text last found, kept with the text's parse (GitHub #2354): a page that asks the same again with nothing changed
//! between is given it. Which document and which version it is of is dom.selector_matching's to say; here are the words and who frees them.
//!
//! IT HOLDS NO NODE. An address in it is read only while the document's version is the one that it was found at, and an element of the
//! document is not freed before the version moved (dom.refcount DocumentCounts.version).
//!
//! THE ARRAY of more than a few finds is that of the lists which the page was given, and the last of them that goes takes the answer with
//! it (`Shared.letGo`). So a document that was asked a thousand things keeps none of them after a collection (GitHub #2424). What the page
//! has asked AGAIN has a hold of its own on its array (cache.SelectorQueryCache `hold`): a loop that drops each list would else look
//! for all anew after each collection (GitHub #2479). That hold goes with the first collection since which nobody asked, or which finds the
//! document changed, and when the page rests.

const std = @import("std");
const Allocator = std.mem.Allocator;
const invariant = @import("invariant");
const hot = invariant.hot;

/// An array of addresses that is written once and then shared: by the lists that a page was given of one search. Before the
/// first are the count of those with the array's length, and the answer that knows it; a holder has the address behind them. On its document's thread alone.
pub const Shared = struct {
    const Head = extern struct {
        holders: u32,
        words: u32,
        /// The answer that is remembered of the array, which the array outlives or tells.
        answer: ?*Answer,
    };

    /// The words before the first address, which whoever fills an array leaves free.
    pub const head_words = @divExact(@sizeOf(Head), @sizeOf(usize));

    fn head(addresses: [*]usize) callconv(hot) *Head {
        return @ptrCast(addresses - head_words);
    }

    /// `words`, all of an allocation whose first `head_words` are free, with one holder.
    pub fn begin(words: []usize) [*]usize {
        const addresses = words.ptr + head_words;
        head(addresses).* = .{ .holders = 1, .words = @intCast(words.len), .answer = null };
        return addresses;
    }

    /// The words that the array takes.
    pub fn wordsOf(addresses: [*]usize) usize {
        return head(addresses).words;
    }

    /// `answer` is remembered of the array from now on, or none is (null).
    pub fn answers(addresses: [*]usize, answer: ?*Answer) callconv(hot) void {
        head(addresses).answer = answer;
    }

    /// One holder more.
    pub fn hold(addresses: [*]usize) void {
        head(addresses).holders += 1;
    }

    /// One holder less: the last one frees it, and there is no answer of it any more.
    pub fn letGo(addresses: [*]usize, allocator: Allocator) void {
        const its = head(addresses);
        its.holders -= 1;
        if (its.holders != 0) return;
        if (its.answer) |answer| answer.stamp = 0;
        allocator.free((addresses - head_words)[0..its.words]);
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
    /// It was given again since it was found, or since the last collection.
    asked: bool = false,
    /// Its place among those that hold their array.
    held_at: u16 = not_held,
    found: extern union { few: [most_few]usize, shared: [*]usize } = .{ .few = @splat(0) },

    pub const not_held = std.math.maxInt(u16);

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
