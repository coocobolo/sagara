const std = @import("std");
const builtin = @import("builtin");

const signal = @import("signal.zig");

test "signal: SIGHUP latch is consumed once" {
    if (builtin.os.tag == .windows) return;
    signal.install();
    while (signal.takeHup()) {}

    try std.posix.raise(.HUP);
    try std.testing.expect(signal.takeHup());
    try std.testing.expect(!signal.takeHup());
}

test "signal: installing twice keeps one latch" {
    if (builtin.os.tag == .windows) return;
    signal.install();
    signal.install();
    while (signal.takeHup()) {}

    try std.posix.raise(.HUP);
    try std.testing.expect(signal.takeHup());
    try std.testing.expect(!signal.takeHup());
}
