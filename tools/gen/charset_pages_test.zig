//! Tests for the xterm charset-table parser. The header is vendored input, so
//! a truncated macro or a short `U+` value must be reported, never panic.

const std = @import("std");
const testing = std.testing;

const charset = @import("charset_pages.zig");

test "gen charset: macroBody balances braces and rejects a truncated body" {
    const ok =
        \\#define map_foo(code) \
        \\    switch (code) { \
        \\    default: break; \
        \\    }
        \\
    ;
    const body = try charset.macroBody(ok, "foo");
    try testing.expect(std.mem.indexOf(u8, body, "switch") != null);

    const truncated =
        \\#define map_foo(code) \
        \\    switch (code) { \
        \\    default: break;
        \\
    ;
    try testing.expectError(error.BadMacro, charset.macroBody(truncated, "foo"));
}

test "gen charset: macroBody skips an empty fallback definition" {
    const header =
        \\#define map_foo(code) /* nothing */
        \\#define map_foo(code) \
        \\    switch (code) { default: break; }
        \\
    ;
    const body = try charset.macroBody(header, "foo");
    try testing.expect(std.mem.indexOf(u8, body, "switch") != null);
}

test "gen charset: parseEntry reads a short XK_U+ value without slicing past the end" {
    // The parent commit sliced value[u + 2 .. u + 6] and panicked when the
    // value had fewer than four hex digits.
    const short = try charset.parseEntry("MAP(0x41, XK_U+4)", 0, 0);
    try testing.expectEqual(@as(u16, 4), short.cp);

    const ok = try charset.parseEntry("MAP(0x41, XK_U+0041)", 0, 0);
    try testing.expectEqual(@as(u16, 0x41), ok.cp);

    try testing.expectError(error.BadEntry, charset.parseEntry("MAP(0x41, XK_U+)", 0, 0));
    try testing.expectError(error.BadEntry, charset.parseEntry("MAP(0x41, XK_U+00411)", 0, 0));
}
