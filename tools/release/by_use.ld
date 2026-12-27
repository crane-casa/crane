/* A program's functions, and the constants that they name, in the order of their
   use (by_use.zig, which writes the use into four bits of the flags of their
   sections). INSERT leaves everything else where the linker puts it without a
   script, and a group that is empty is not there. In front stands as well what
   the compiler and the C library bring themselves, where the program begins and
   how it copies memory: no file that is marked has it, and every program runs it. */
SECTIONS {
  .text.start : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & !0x2000000 & !0x4000000) *(.text .text.*) *compiler_rt*(.text .text.*) *crt1.o(.text) }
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
SECTIONS {
  .rodata.start : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & !0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.first : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & !0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.client : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & !0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.visit : { INPUT_SECTION_FLAGS(!0x400000 & !0x800000 & 0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.leave : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & 0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.most : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & 0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.half : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & 0x2000000 & !0x4000000) *(.rodata .rodata.*) }
  .rodata.quarter : { INPUT_SECTION_FLAGS(!0x400000 & !0x800000 & !0x2000000 & 0x4000000) *(.rodata .rodata.*) }
  .rodata.three : { INPUT_SECTION_FLAGS(0x400000 & !0x800000 & !0x2000000 & 0x4000000) *(.rodata .rodata.*) }
  .rodata.two : { INPUT_SECTION_FLAGS(!0x400000 & 0x800000 & !0x2000000 & 0x4000000) *(.rodata .rodata.*) }
  .rodata.one : { INPUT_SECTION_FLAGS(0x400000 & 0x800000 & !0x2000000 & 0x4000000) *(.rodata .rodata.*) }
}
INSERT BEFORE .rodata;
