//! Neutral width/height pairs shared by the host, frame builder and renderer.
//! Only pure construction, conversion and comparison live here; grid layout
//! and pointer geometry stay in their owning modules.

const std = @import("std");

/// Pixel dimensions of a drawable surface, bounded to u16 grid axes.
pub const Framebuffer = Dimension(u16);

pub fn Dimension(comptime T: type) type {
    return struct {
        width: T,
        height: T,

        const Self = Dimension(T);

        pub const empty: Self = .{ .width = 0, .height = 0 };

        /// Builds a dimension from host pixel counts, returning null when
        /// either axis does not fit T.
        pub fn fromPixels(width: u32, height: u32) ?Self {
            return .{
                .width = std.math.cast(T, width) orelse return null,
                .height = std.math.cast(T, height) orelse return null,
            };
        }

        /// Converts this dimension to f32, exactly for integer T.
        pub fn toF32(self: Self) Dimension(f32) {
            return .{
                .width = if (@typeInfo(T) == .int) @floatFromInt(self.width) else @floatCast(self.width),
                .height = if (@typeInfo(T) == .int) @floatFromInt(self.height) else @floatCast(self.height),
            };
        }

        /// Whether both axes are non-zero.
        pub fn hasArea(self: Self) bool {
            return self.width > 0 and self.height > 0;
        }

        /// Structural equality on both axes.
        pub fn eql(self: Self, other: Self) bool {
            return self.width == other.width and self.height == other.height;
        }
    };
}
