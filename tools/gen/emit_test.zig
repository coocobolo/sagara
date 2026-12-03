//! Escaping tests for emitted Zig string literals. Generator inputs are
//! vendored data files, so a raw quote or backslash must not reach the
//! generated source.

const std = @import("std");
const testing = std.testing;

const emit = @import("emit.zig");

fn literal(buf: []u8, text: []const u8) ![]const u8 {
    var w: std.Io.Writer = .fixed(buf);
    try emit.writeStringLiteral(&w, text);
    return w.buffered();
}

test "gen emit: escapes quotes, backslashes and control bytes" {
    var buf: [64]u8 = undefined;

    try testing.expectEqualStrings("plain", try literal(&buf, "plain"));
    try testing.expectEqualStrings("a\\\"b", try literal(&buf, "a\"b"));
    try testing.expectEqualStrings("a\\\\b", try literal(&buf, "a\\b"));
    try testing.expectEqualStrings("a\\nb\\rc\\td", try literal(&buf, "a\nb\rc\td"));
    try testing.expectEqualStrings("\\x01\\x7f", try literal(&buf, "\x01\x7f"));
}

test "gen emit: passes printable non-ASCII bytes through unchanged" {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings("\xc3\xa9", try literal(&buf, "\xc3\xa9"));
}
