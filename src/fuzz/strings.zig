//! OSC and DCS fuzz target: sequences built from a known introducer, a
//! code or DCS header, a random payload and a random terminator (BEL,
//! ST, ESC with another final, CAN, SUB or none), fed to a `Terminal`
//! after an optional prefix, then followed by plain text.
//!
//! Invariants:
//!   - no panic, safety check or leak;
//!   - `invariants.expectTerminal` after every sequence;
//!   - a sequence ended by BEL (OSC) or ST leaves the parser in ground;
//!   - an OSC 0, 1 or 2 not ended by BEL or ST (ESC 7, CAN, SUB or
//!     none) leaves the title and icon name as they were, as in xterm.

const std = @import("std");
const testing = std.testing;

const harness = @import("harness.zig");
const invariants = @import("invariants.zig");
const Source = harness.Source;
const term = @import("../term/term.zig");
const UrlTable = @import("../term/UrlTable.zig");
const test_option = @import("../term/test_fixtures.zig").test_option;

const Terminal = term.Terminal(test_option);

const osc_codes = [_][]const u8{
    "0", "1", "2", "4", "7", "8", "10", "11", "12", "17", "19", "52", "104", "110", "111", "112", "133", "",
};
const dcs_headers = [_][]const u8{ "$q", "+q", "q", "1;2|", "0;1$t", "2000p", "" };

const Kind = enum { osc, dcs };
const Terminator = enum { bel, st, st_c1, esc_other, can, sub, none };

/// What `sequence` appended, for the checks after it is fed.
const Built = struct {
    kind: Kind,
    /// OSC code, or "" for DCS.
    code: []const u8,
    end: Terminator,

    /// Whether this is an OSC that sets the title or icon name.
    fn setsTitle(self: Built) bool {
        if (self.kind != .osc) return false;
        for ([_][]const u8{ "0", "1", "2" }) |c| {
            if (std.mem.eql(u8, self.code, c)) return true;
        }
        return false;
    }

    /// Whether this is an OSC 8 that would change the current link.
    fn setsHyperlink(self: Built) bool {
        return self.kind == .osc and std.mem.eql(u8, self.code, "8");
    }

    /// Whether the string was abandoned rather than terminated.
    fn dropped(self: Built) bool {
        return switch (self.end) {
            .esc_other, .can, .sub, .none => true,
            // In UTF-8 a lone 0x9C is not ST, so it is neither.
            .bel, .st, .st_c1 => false,
        };
    }
};

fn sequence(src: *Source, out: *std.ArrayList(u8), gpa: std.mem.Allocator) !Built {
    const kind = src.pick("kind", Kind);
    var code: []const u8 = "";
    switch (kind) {
        .osc => {
            try out.appendSlice(gpa, "\x1b]");
            code = osc_codes[src.index("osc code", osc_codes.len)];
            try out.appendSlice(gpa, code);
            if (src.chance("separator", 1, 7)) {} else try out.append(gpa, ';');
        },
        .dcs => {
            try out.appendSlice(gpa, "\x1bP");
            try out.appendSlice(gpa, dcs_headers[src.index("dcs header", dcs_headers.len)]);
        },
    }
    // Up to past the 1024-byte string buffers. Bytes that end or cancel
    // a string are swapped out; only the terminator supplies them.
    var buf: [1200]u8 = undefined;
    const payload = buf[0..src.range("payload len", usize, 0, buf.len)];
    src.bytes("payload", payload);
    for (payload) |b| {
        try out.append(gpa, switch (b) {
            0x07, 0x18, 0x1A, 0x1B => '.',
            0x80...0x9F => b + 0x20, // keep C1 out in latin1/8-bit runs
            else => b,
        });
    }
    const end = src.pick("terminator", Terminator);
    try out.appendSlice(gpa, switch (end) {
        .bel => if (kind == .osc) "\x07" else "\x1b\\",
        .st => "\x1b\\",
        .st_c1 => "\x9c",
        .esc_other => "\x1b7",
        .can => "\x18",
        .sub => "\x1a",
        .none => "",
    });
    return .{ .kind = kind, .code = code, .end = end };
}

fn run(src: *Source) !void {
    const gpa = testing.allocator;
    var t: Terminal = try .init(gpa);
    defer t.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);

    // A seed is a prefix: modes, an unfinished sequence, anything.
    var prefix_buf: [256]u8 = undefined;
    t.feed(src.chunk("prefix", &prefix_buf));
    try invariants.expectTerminal(&t);

    var count: usize = 0;
    while (count < 8 and !src.done("sequence", 3)) : (count += 1) {
        out.clearRetainingCapacity();
        const built = try sequence(src, &out, gpa);
        var title: [term.max_title_len]u8 = undefined;
        const old_title = title[0..t.getTitle().len];
        @memcpy(old_title, t.getTitle());
        var icon: [term.max_title_len]u8 = undefined;
        const old_icon = icon[0..t.getIconName().len];
        @memcpy(old_icon, t.getIconName());
        var old_link_buf: [UrlTable.max_len]u8 = undefined;
        const old_link = if (t.hyperlink()) |link| old_link_buf[0..link.len] else null;
        if (old_link) |link| @memcpy(link, t.hyperlink().?);

        t.feed(out.items);
        try invariants.expectTerminal(&t);
        // In UTF-8 a lone 0x9C is not ST, so only the 7-bit forms count.
        if (built.end == .bel or built.end == .st) try testing.expectEqual(.ground, t.parser.state);
        if (built.setsTitle() and built.dropped()) {
            try testing.expectEqualStrings(old_title, t.getTitle());
            try testing.expectEqualStrings(old_icon, t.getIconName());
        }
        // The parser may dispatch a shorter payload than the generator made,
        // so only the table's bound is invariant, not the generated length.
        try testing.expect(t.getTitle().len <= term.max_title_len);
        try testing.expect(t.getIconName().len <= term.max_title_len);
        // An abandoned OSC 8 never dispatches, so the pen link is unchanged.
        if (built.setsHyperlink() and built.dropped()) {
            if (old_link) |link| {
                try testing.expectEqualStrings(link, t.hyperlink().?);
            } else {
                try testing.expect(t.hyperlink() == null);
            }
        }
        t.events.clear();
    }
}

const seeds = [_][]const u8{
    "",
    "text before ",
    "\x1b]",
    "\x1bP",
    "\x1b[?1049h",
    "\x1b G\x1b[62;0\"p",
    "\x1b%@",
    "\xe2\x82",
    "\x1b]8;;https://example.com\x1b\\link\x1b]8;;\x1b\\\n",
    "\x1b]8;;https://example.com\x07link\x1b]8;;\x07next",
    "\x1b]8;;mailto:user@example.com\x1b\\mail\x1b]8;;\x1b\\",
    "\x1b]8;;https://example.com\x18abandoned",
};

const regressions = [_][]const u8{
    // OSC 104;92: resetIndexed read theme_ansi past index 15.
    @embedFile("testdata/strings/crash-e8145383ab77366a.bin"),
    @embedFile("testdata/strings/crash-ed164ebbbc5f58b5.bin"),
};

test "fuzz strings" {
    try harness.fuzz(run, &seeds, &regressions);
}

test "fuzz strings: seeded mutations" {
    try harness.seeded(run, &seeds, 0x05C5_7A11);
}
