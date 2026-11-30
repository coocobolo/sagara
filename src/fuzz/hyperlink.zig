//! Hyperlink fuzz target: OSC 8 URIs, the scheme allowlist, and URL/style
//! liveness across terminators, resets and resizes. The checks cover no panic,
//! safety check or leak, `invariants.expectTerminal` after every step, every
//! live style with a link ID resolving to a live URL, and `hyperlink.openCommand`
//! being null exactly when disabled, unknown or not allowed, and non-empty
//! otherwise.

const std = @import("std");
const testing = std.testing;

const harness = @import("harness.zig");
const invariants = @import("invariants.zig");
const Source = harness.Source;
const term = @import("../term/term.zig");
const UrlTable = @import("../term/UrlTable.zig");
const test_option = @import("../term/test_fixtures.zig").test_option;
const hyperlink = @import("../hyperlink.zig");
const config_hyperlink = @import("../config/hyperlink.zig");

const Terminal = term.Terminal(test_option);
const Scheme = config_hyperlink.Scheme;
const Hyperlink = config_hyperlink.Hyperlink;

const schemes = [_][]const u8{
    "http", "https", "mailto", "file", "HTTP", "FILE", "ftp", "weird+scheme",
};

fn expectLinks(t: *const Terminal) !void {
    inline for (.{ "primary", "alternate" }) |name| {
        const screen = &@field(t, name);
        var it = screen.styles.live.iterator(.{});
        while (it.next()) |id| {
            const link = screen.styles.get(@intCast(id)).linkId();
            if (link != 0) try testing.expect(screen.urls.get(link) != null);
        }
    }
}

fn allowed(uri: []const u8, option: Hyperlink) bool {
    const colon = std.mem.findScalar(u8, uri, ':') orelse return false;
    inline for (@typeInfo(Scheme).@"enum".fields) |field| {
        if (std.ascii.eqlIgnoreCase(uri[0..colon], field.name)) {
            return option.schemes.contains(@enumFromInt(field.value));
        }
    }
    return false;
}

fn run(src: *Source) !void {
    const gpa = testing.allocator;
    var t: Terminal = try .init(gpa);
    defer t.deinit(gpa);

    var option: Hyperlink = .{};
    option.enabled = !src.chance("disabled", 7, 1);
    option.schemes = .empty;
    inline for ([_]Scheme{ .http, .https, .mailto, .file }) |scheme| {
        if (src.chance("allow scheme", 2, 3)) option.schemes.insert(scheme);
    }
    if (src.chance("custom opener", 1, 4)) option.open_command = "test-open";

    var uri_buf: [harness.max_input + 16]u8 = undefined;
    const scheme = schemes[src.index("scheme", schemes.len)];
    var len: usize = 0;
    @memcpy(uri_buf[0..scheme.len], scheme);
    len = scheme.len;
    uri_buf[len] = ':';
    len += 1;
    var path_buf: [harness.max_input]u8 = undefined;
    const path = src.chunk("uri", &path_buf);
    @memcpy(uri_buf[len..][0..path.len], path);
    len += path.len;
    const uri = uri_buf[0..len];

    const command = hyperlink.openCommand(uri, option);
    if (!option.enabled or !allowed(uri, option)) {
        try testing.expect(command == null);
    } else {
        try testing.expect(command != null and command.?.len > 0);
    }

    var seq_buf: [harness.max_input + 32]u8 = undefined;
    const intro = "\x1b]8;;";
    @memcpy(seq_buf[0..intro.len], intro);
    var n: usize = intro.len;
    @memcpy(seq_buf[n..][0..uri.len], uri);
    n += uri.len;
    const ending = if (src.chance("bel", 1, 2)) "\x07" else "\x1b\\";
    @memcpy(seq_buf[n..][0..ending.len], ending);
    n += ending.len;
    t.feed(seq_buf[0..n]);
    try invariants.expectTerminal(&t);
    try expectLinks(&t);

    t.feed("text");
    try invariants.expectTerminal(&t);
    try expectLinks(&t);

    if (src.chance("reset", 1, 2)) t.feed("\x1b]8;;\x1b\\");
    if (src.chance("ris", 1, 8)) t.feed("\x1bc");
    if (src.chance("resize", 1, 4)) t.resize(9, 17);
    try invariants.expectTerminal(&t);
    try expectLinks(&t);

    // A bounded deterministic churn reaches URL saturation, so the miss gate
    // and the combined sweep are checked on live styles. It is rare because
    // each input then inserts ~1k URIs: on every input it made CI's adaptive
    // chunk sizing overshoot the 2-minute fuzz budget by tens of minutes.
    if (src.chance("url churn", 31, 1)) {
        const churn = src.range("url churn length", usize, UrlTable.capacity / 2, UrlTable.capacity + 128);
        var churn_buf: [48]u8 = undefined;
        for (0..churn) |i| {
            const churn_uri = try std.fmt.bufPrint(&churn_buf, "https://churn.example/{d}", .{i});
            t.feed("\x1b]8;;");
            t.feed(churn_uri);
            t.feed("\x07");
            if (i % 64 == 0) {
                try invariants.expectTerminal(&t);
                try expectLinks(&t);
            }
        }
    }
    try invariants.expectTerminal(&t);
    try expectLinks(&t);
}

const seeds = [_][]const u8{
    "http://example.com\x1b\\text",
    "FILE:///etc/hostname\x07",
    "mailto:a@b\x1b\\",
    "file:///\x1b\\",
    "ftp://blocked\x1b\\",
    "https://\xff\xfe\x1b\\",
    // With the prepended scheme and colon this lands at or just over the
    // 1024-byte table limit, depending on the scheme the fuzzer picks.
    "u" ** 1018,
};

const regressions = [_][]const u8{
    @embedFile("testdata/hyperlink/crash-41aa23b69861a042.bin"),
    @embedFile("testdata/hyperlink/crash-a195b07b0122eaec.bin"),
};

test "fuzz hyperlink" {
    try harness.fuzz(run, &seeds, &regressions);
}

test "fuzz hyperlink: seeded mutations" {
    try harness.seeded(run, &seeds, 0x4C494E4B);
}
