/* A program's functions in the order of their use (by_use.zig, which sets the
   two bits in the flags of their sections). INSERT leaves everything else where
   the linker puts it without a script, and a group that is empty is not there. */
SECTIONS {
  .text.start : { INPUT_SECTION_FLAGS(0x400000 & !0x800000) *(.text .text.*) }
  .text.often : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000) *(.text .text.*) }
  .text.some : { INPUT_SECTION_FLAGS(0x400000 & 0x800000) *(.text .text.*) }
}
INSERT BEFORE .text;
