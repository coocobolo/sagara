//! Tests for the Wayland protocol-table sanitizer. Its input comes from
//! `wayland-scanner`, so an unknown or unbalanced preprocessor directive must
//! fail the build rather than leak into the emitted C.

const std = @import("std");
const testing = std.testing;

const wayland = @import("wayland_proto.zig");

test "gen wayland: directiveName reads the directive word only" {
    try testing.expectEqualStrings("define", wayland.directiveName("#define FOO 1").?);
    try testing.expectEqualStrings("ifdef", wayland.directiveName("#  ifdef X").?);
    try testing.expectEqualStrings("include", wayland.directiveName("#include <x.h>").?);
    try testing.expect(wayland.directiveName("extern int x;") == null);
}

test "gen wayland: emitSanitized rejects an unbalanced conditional" {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    var seen: std.StringHashMapUnmanaged(void) = .empty;

    try testing.expectError(
        error.UnbalancedPreprocessor,
        wayland.emitSanitized(&w, testing.allocator, &seen, "#ifndef WL_PRIVATE\nint x;\n"),
    );
}
