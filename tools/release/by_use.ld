/* A program's functions in the order of their use (by_use.zig, which writes the
   use into four bits of the flags of their sections). INSERT leaves everything
   else where the linker puts it without a script, and a group that is empty is
   not there. */
SECTIONS {
  .text.start : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & !0x2000000 & !0x4000000) *(.text .text.*) }
  .text.first : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & !0x2000000 & !0x4000000) *(.text .text.*) }
  .text.client : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & !0x2000000 & !0x4000000) *(.text .text.*) }
  .text.visit : { INPUT_SECTION_FLAGS(!0x400000 & !0x800000 & 0x2000000 & !0x4000000) *(.text .text.*) }
  .text.leave : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & 0x2000000 & !0x4000000) *(.text .text.*) }
  .text.most : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & 0x2000000 & !0x4000000) *(.text .text.*) }
  .text.half : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & 0x2000000 & !0x4000000) *(.text .text.*) }
  .text.quarter : { INPUT_SECTION_FLAGS(!0x400000 & !0x800000 & !0x2000000 & 0x4000000) *(.text .text.*) }
  .text.three : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & !0x2000000 & 0x4000000) *(.text .text.*) }
  .text.two : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & !0x2000000 & 0x4000000) *(.text .text.*) }
  .text.one : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & !0x2000000 & 0x4000000) *(.text .text.*) }
}
INSERT BEFORE .text;
