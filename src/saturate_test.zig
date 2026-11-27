const std = @import("std");
const testing = std.testing;

const saturate = @import("saturate.zig");

test "saturate: floatToInt clamps NaN, infinities, and out-of-range values" {
    const limit: i32 = std.math.maxInt(u16);
    try testing.expectEqual(@as(i32, 0), saturate.floatToInt(i32, std.math.nan(f64), -limit, limit));
    try testing.expectEqual(limit, saturate.floatToInt(i32, std.math.inf(f64), -limit, limit));
    try testing.expectEqual(-limit, saturate.floatToInt(i32, -std.math.inf(f64), -limit, limit));
    try testing.expectEqual(limit, saturate.floatToInt(i32, @as(f64, 1e12), -limit, limit));
    try testing.expectEqual(-limit, saturate.floatToInt(i32, @as(f64, -1e12), -limit, limit));
    try testing.expectEqual(@as(i32, 42), saturate.floatToInt(i32, @as(f64, 42.9), -limit, limit));
    try testing.expectEqual(@as(i32, -42), saturate.floatToInt(i32, @as(f64, -42.9), -limit, limit));

    try testing.expectEqual(@as(u32, 0), saturate.floatToInt(u32, std.math.nan(f32), 0, 1000));
    try testing.expectEqual(@as(u32, 1000), saturate.floatToInt(u32, std.math.inf(f32), 0, 1000));
    try testing.expectEqual(@as(u32, 0), saturate.floatToInt(u32, -std.math.inf(f32), 0, 1000));
    try testing.expectEqual(@as(u32, 1000), saturate.floatToInt(u32, @as(f32, 1e20), 0, 1000));
}
