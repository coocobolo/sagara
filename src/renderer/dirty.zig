const std = @import("std");

const IntegerSet = @import("../flag_set.zig").IntegerSet;

pub const Bits = packed struct(u8) {
    cells: bool = false,
    selection: bool = false,
    cursor: bool = false,
    scrollbar: bool = false,
    blink: bool = false,
    overlay: bool = false,
    _: u2 = 0,
};

pub const DirtyFlags = IntegerSet(Bits);

comptime {
    std.debug.assert(@sizeOf(DirtyFlags) == 1);
}
