/* The linker writes its own name and version into .comment. Without it, each build of Zig 0.16.0 gives the same program. */
SECTIONS { /DISCARD/ : { *(.comment) } } INSERT AFTER .bss;
