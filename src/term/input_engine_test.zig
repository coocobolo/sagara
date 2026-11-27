const std = @import("std");
const testing = std.testing;

const InputEngine = @import("InputEngine.zig");
const CellKind = @import("cell.zig").Kind;

/// Records what the engine writes, in order.
const FakeSink = struct {
    const Put = struct { cp: u21, kind: CellKind, len: usize = 1 };

    buf: [32]Put = undefined,
    len: usize = 0,

    fn puts(self: *const FakeSink) []const Put {
        return self.buf[0..self.len];
    }

    fn record(self: *FakeSink, put: Put) void {
        self.buf[self.len] = put;
        self.len += 1;
    }

    pub fn putCharKind(self: *FakeSink, cp: u21, kind: CellKind) void {
        self.record(.{ .cp = cp, .kind = kind });
    }

    pub fn putChar(self: *FakeSink, cp: u21) void {
        self.record(.{ .cp = cp, .kind = .narrow });
    }

    pub fn putChars(self: *FakeSink, bytes: []const u8) void {
        for (bytes) |b| self.putChar(b);
    }

    pub fn putGrapheme(self: *FakeSink, cps: []const u21, kind: CellKind) !void {
        self.record(.{ .cp = cps[0], .kind = kind, .len = cps.len });
    }

    /// Grows the last recorded cell's cluster, or drops the mark if none.
    pub fn attachCombining(self: *FakeSink, cp: u21) void {
        _ = cp;
        if (self.len == 0) return;
        self.buf[self.len - 1].len += 1;
    }
};

/// Mirrors `Terminal.feedUtf8` for printable text: ASCII flushes the
/// pending cluster and goes straight to the sink, as the parser's
/// `print` would; high bytes go through the engine.
fn feedText(engine: *InputEngine, sink: *FakeSink, bytes: []const u8) void {
    for (bytes) |b| {
        if (b < 0x80) {
            engine.abortSequence(sink);
            engine.flush(sink);
            sink.putChars(&.{b});
        } else {
            engine.feedByte(sink, b);
        }
    }
}

test "ascii run passes through" {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    feedText(&engine, &sink, "hi!");
    try testing.expectEqual(@as(usize, 3), sink.len);
    try testing.expectEqual(@as(u21, 'h'), sink.puts()[0].cp);
    try testing.expectEqual(@as(u21, '!'), sink.puts()[2].cp);
}

test "2-byte utf-8 split across feeds" {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    feedText(&engine, &sink, "\xC3");
    try testing.expect(engine.inSequence());
    try testing.expectEqual(@as(usize, 0), sink.len);
    feedText(&engine, &sink, "\xA9");
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0xE9, .kind = .narrow }, sink.puts()[0]);
}

test "4-byte utf-8 split across feeds" {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    feedText(&engine, &sink, "\xF0\x9F");
    feedText(&engine, &sink, "\x98\x80");
    // Held back as a pending cluster until the next boundary.
    try testing.expect(engine.hasPendingCluster());
    try testing.expectEqual(@as(usize, 0), sink.len);
    engine.finish(&sink);
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x1F600, .kind = .wide_left }, sink.puts()[0]);
}

fn expectCps(sink: *const FakeSink, want: []const u21) !void {
    try testing.expectEqual(want.len, sink.len);
    for (want, sink.puts()) |cp, put| try testing.expectEqual(cp, put.cp);
}

const fffd = InputEngine.replacement_char;

/// Feeds each chunk in turn, then ends the stream.
fn feedChunks(chunks: []const []const u8) FakeSink {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    for (chunks) |c| feedText(&engine, &sink, c);
    engine.finish(&sink);
    return sink;
}

test "invalid utf-8: cut sequence and bad lead become u+fffd" {
    const sink = feedChunks(&.{"\xC3A\xFFB"});
    try expectCps(&sink, &.{ fffd, 'A', fffd, 'B' });
}

test "invalid utf-8: lead cut by ascii" {
    const sink = feedChunks(&.{"\xC3\x41"});
    try expectCps(&sink, &.{ fffd, 'A' });
}

test "invalid utf-8: overlong C0 AF is two subparts" {
    const sink = feedChunks(&.{"\xC0\xAF"});
    try expectCps(&sink, &.{ fffd, fffd });
}

test "invalid utf-8: surrogate ED A0 80 is three subparts" {
    const sink = feedChunks(&.{"\xED\xA0\x80"});
    try expectCps(&sink, &.{ fffd, fffd, fffd });
}

test "invalid utf-8: above U+10FFFF F4 90 80 80 is four subparts" {
    const sink = feedChunks(&.{"\xF4\x90\x80\x80"});
    try expectCps(&sink, &.{ fffd, fffd, fffd, fffd });
}

test "invalid utf-8: valid prefix then bad continuation" {
    // E2 82 is a valid prefix of U+20AC; 41 cuts it: one U+FFFD.
    const sink = feedChunks(&.{"\xE2\x82\x41"});
    try expectCps(&sink, &.{ fffd, 'A' });
}

test "invalid utf-8: split across feeds" {
    var sink = feedChunks(&.{ "\xED", "\xA0\x80" });
    try expectCps(&sink, &.{ fffd, fffd, fffd });
    sink = feedChunks(&.{ "\xF0\x9F", "A" });
    try expectCps(&sink, &.{ fffd, 'A' });
    sink = feedChunks(&.{ "\xF0\x9F\x98", "\xF0\x9F\x98\x80" });
    try expectCps(&sink, &.{ fffd, 0x1F600 });
}

test "invalid utf-8: truncated at end of stream" {
    const sink = feedChunks(&.{"\xE4\xB8"});
    try expectCps(&sink, &.{fffd});
}

test "wide cjk" {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    feedText(&engine, &sink, "\xE4\xB8\xAD"); // U+4E2D
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x4E2D, .kind = .wide_left }, sink.puts()[0]);
}

test "reset drops pending state" {
    var engine: InputEngine = .init(.wide);
    var sink: FakeSink = .{};
    feedText(&engine, &sink, "\xF0\x9F\x98\x80\xC3");
    engine.reset();
    try testing.expect(!engine.inSequence());
    try testing.expect(!engine.hasPendingCluster());
    try testing.expectEqual(@as(usize, 0), sink.len);
    try testing.expectEqual(.wide, engine.wcwidth_ambiguous_width);
}

test "combining mark attaches to ascii base" {
    const sink = feedChunks(&.{"e\xCC\x81"});
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 'e', .kind = .narrow, .len = 2 }, sink.puts()[0]);
}

test "combining mark attaches to latin fast-path base" {
    const sink = feedChunks(&.{"\xC3\xA9\xCC\x81"}); // U+00E9 U+0301
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0xE9, .kind = .narrow, .len = 2 }, sink.puts()[0]);
}

test "grapheme: regional indicator flag pair promotes to wide" {
    // 🇦🇺 U+1F1E6 U+1F1FA
    const sink = feedChunks(&.{"\xF0\x9F\x87\xA6\xF0\x9F\x87\xBA"});
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x1F1E6, .kind = .wide_left, .len = 2 }, sink.puts()[0]);
}

test "grapheme: VS16 promotes text emoji to wide" {
    // ⚠️ U+26A0 U+FE0F
    const sink_warn = feedChunks(&.{"\xE2\x9A\xA0\xEF\xB8\x8F"});
    try testing.expectEqual(@as(usize, 1), sink_warn.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x26A0, .kind = .wide_left, .len = 2 }, sink_warn.puts()[0]);

    // ℹ️ U+2139 U+FE0F
    const sink_info = feedChunks(&.{"\xE2\x84\xB9\xEF\xB8\x8F"});
    try testing.expectEqual(@as(usize, 1), sink_info.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x2139, .kind = .wide_left, .len = 2 }, sink_info.puts()[0]);
}

test "grapheme: keycap sequences promote to wide" {
    // 1️⃣ U+0031 U+FE0F U+20E3
    // Note: ASCII base followed by non-ASCII combiner sequence
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};
    // Feed '1', then VS16, then enclosing keycap
    feedText(&engine, &sink, "1\xEF\xB8\x8F\xE2\x83\xA3");
    engine.flush(&sink);
    try testing.expectEqual(@as(usize, 1), sink.len);
}

test "grapheme: VS15 demotes wide emoji to narrow" {
    // ☕︎ U+2615 U+FE0E
    const sink = feedChunks(&.{"\xE2\x98\x95\xEF\xB8\x8E"});
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x2615, .kind = .narrow, .len = 2 }, sink.puts()[0]);
}

test "grapheme: emoji ZWJ sequence is wide" {
    // 👨‍👩‍👧 U+1F468 U+200D U+1F469 U+200D U+1F467
    const sink = feedChunks(&.{"\xF0\x9F\x91\xA8\xE2\x80\x8D\xF0\x9F\x91\xA9\xE2\x80\x8D\xF0\x9F\x91\xA7"});
    try testing.expectEqual(@as(usize, 1), sink.len);
    try testing.expectEqual(FakeSink.Put{ .cp = 0x1F468, .kind = .wide_left, .len = 5 }, sink.puts()[0]);
}

test "feedHighBytes: 2/3/4-byte valid runs, ASCII stop, and ill-formed fallback" {
    var engine: InputEngine = .init(.narrow);
    var sink: FakeSink = .{};

    // Valid 2-byte (é), 3-byte (中), 4-byte (😀), then stops at ASCII 'x'.
    const sample = "\xC3\xA9\xE4\xB8\xAD\xF0\x9F\x98\x80x";
    const consumed = engine.feedHighBytes(&sink, sample);
    try testing.expectEqual(sample.len - 1, consumed);
    engine.finish(&sink);
    try expectCps(&sink, &.{ 0xE9, 0x4E2D, 0x1F600 });

    // Overlong 3-byte, surrogate, and >U+10FFFF fall back to maximal-subpart U+FFFD.
    sink = .{};
    _ = engine.feedHighBytes(&sink, "\xE0\x80\xAF\xED\xA0\x80\xF4\x90\x80\x80");
    engine.finish(&sink);
    try expectCps(&sink, &.{ fffd, fffd, fffd, fffd, fffd, fffd, fffd, fffd, fffd, fffd });
}
