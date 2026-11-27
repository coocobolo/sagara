const std = @import("std");

pub fn Dimension(comptime T: type) type {
    return struct {
        width: T,
        height: T,

        const Self = Dimension(T);

        pub const empty: Self = .{ .width = 0, .height = 0 };
    };
}

/// Converts host framebuffer dimensions into `Dimension(u16)`, returning null
/// when either axis exceeds `u16` range.
pub fn framebufferDimension(width: u32, height: u32) ?Dimension(u16) {
    const w = std.math.cast(u16, width) orelse return null;
    const h = std.math.cast(u16, height) orelse return null;
    return .{ .width = w, .height = h };
}
