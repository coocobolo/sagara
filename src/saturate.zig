//! Pure saturating numeric conversions shared across host and config boundaries.

const std = @import("std");

/// Converts a floating-point `value` to integer type `T`, saturating into
/// `[min_val, max_val]`. NaN maps to `min_val` (or 0 when `min_val <= 0 <= max_val`),
/// and `±Inf` maps to the corresponding endpoint.
pub fn floatToInt(comptime T: type, value: anytype, min_val: T, max_val: T) T {
    std.debug.assert(min_val <= max_val);
    const F = if (@TypeOf(value) == comptime_float) f64 else @TypeOf(value);
    const v: F = value;
    if (std.math.isNan(v)) {
        return if (min_val <= 0 and max_val >= 0) 0 else min_val;
    }
    const min_f: F = @floatFromInt(min_val);
    const max_f: F = @floatFromInt(max_val);
    if (v <= min_f) return min_val;
    if (v >= max_f) return max_val;
    return @intFromFloat(v);
}
