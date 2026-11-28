const std = @import("std");
const testing = std.testing;
const posix = std.posix;
const system = posix.system;

const Option = @import("../term/term.zig").Option;
const Theme = @import("../color/Theme.zig");
const pipe = @import("../termio/pipe.zig");
const Pty = @import("../termio/pty.zig").Posix;

const root = @import("root.zig");
const threaded = @import("threaded.zig");
const latency_trace = @import("latency_trace.zig");

const test_option: Option = .{
    .max_rows = 24,
    .max_cols = 80,
    .max_scrollback = 100,
};

fn sleepNs(ns: u64) void {
    const req: posix.timespec = .{
        .sec = @intCast(ns / 1_000_000_000),
        .nsec = @intCast(ns % 1_000_000_000),
    };
    var rem: posix.timespec = undefined;
    _ = system.nanosleep(&req, &rem);
}

var startup_wake_count: std.atomic.Value(u32) = .init(0);

fn onStartupWake() void {
    _ = startup_wake_count.fetchAdd(1, .release);
}

test "ThreadedDriver: wakeup_fn in Options fires for PTY output queued before create" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    // Queue output before the driver and worker thread exist.
    const msg = "early prompt\r\n";
    try testing.expectEqual(@as(isize, msg.len), system.write(sv[1], msg, msg.len));

    startup_wake_count.store(0, .release);
    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
        .wakeup_fn = onStartupWake,
    };

    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    var retries: usize = 2000;
    while (retries > 0) : (retries -= 1) {
        if (startup_wake_count.load(.acquire) > 0) break;
        std.Thread.yield() catch {};
        sleepNs(1_000_000);
    }
    try testing.expect(startup_wake_count.load(.acquire) > 0);
}

test "ThreadedDriver: takeEvents never yields 0x0 on back-to-back resize events" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
    };

    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    // Simulate the exact TOCTOU window: first resize was consumed via
    // `shared_events.take()`, second resize is stored while `.resize` is
    // re-armed, then two consecutive `takeEvents()` calls run.
    const r2: u32 = (@as(u32, 40) << 16) | @as(u32, 120);
    driver.shared_resize.store(r2, .release);
    driver.shared_events.set(root.EventSet.of(.resize));

    const first = driver.takeEvents();
    const res1 = first.getResize() orelse return error.MissingResize;
    try testing.expectEqual(@as(u16, 40), res1.rows);
    try testing.expectEqual(@as(u16, 120), res1.cols);

    // A second `.resize` bit arriving right after the first `take()` must
    // still observe the latest dimensions, never 0x0.
    driver.shared_events.set(root.EventSet.of(.resize));
    const second = driver.takeEvents();
    const res2 = second.getResize() orelse return error.MissingResize;
    try testing.expectEqual(@as(u16, 40), res2.rows);
    try testing.expectEqual(@as(u16, 120), res2.cols);
}

var nonvisual_wake_count: std.atomic.Value(u32) = .init(0);

fn onNonVisualWake() void {
    _ = nonvisual_wake_count.fetchAdd(1, .release);
}

fn waitForWake(counter: *const std.atomic.Value(u32), target: u32) bool {
    var retries: usize = 2000;
    while (retries > 0) : (retries -= 1) {
        if (counter.load(.acquire) >= target) return true;
        std.Thread.yield() catch {};
        sleepNs(1_000_000);
    }
    return counter.load(.acquire) >= target;
}

test "ThreadedDriver: non-visual BEL and OSC 2 title events invoke wakeup_fn" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    nonvisual_wake_count.store(0, .release);
    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
        .wakeup_fn = onNonVisualWake,
    };

    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    // First settle an initial frame so later non-visual sequences don't dirty cells.
    _ = system.write(sv[1], "ready", 5);
    try testing.expect(waitForWake(&nonvisual_wake_count, 1));
    _ = try driver.pollAndDrain();
    _ = driver.getFrame();

    const after_ready = nonvisual_wake_count.load(.acquire);

    // BEL does not modify cells or cursor, so `snapshot()` returns false.
    _ = system.write(sv[1], "\x07", 1);
    try testing.expect(waitForWake(&nonvisual_wake_count, after_ready + 1));
    const bel_ev = try driver.pollAndDrain();
    try testing.expect(bel_ev.has(.bell));

    const after_bel = nonvisual_wake_count.load(.acquire);

    // OSC 2 title change also leaves cells unchanged.
    const osc_title = "\x1b]2;audit-title\x07";
    _ = system.write(sv[1], osc_title, osc_title.len);
    try testing.expect(waitForWake(&nonvisual_wake_count, after_bel + 1));
    const title_ev = try driver.pollAndDrain();
    try testing.expect(title_ev.has(.title));

    var title_buf: [256:0]u8 = undefined;
    try testing.expectEqualStrings("audit-title", driver.copyTitle(&title_buf));
}

test "ThreadedDriver: copyLink reads URLs above the frame cap" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    nonvisual_wake_count.store(0, .release);
    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
        .wakeup_fn = onNonVisualWake,
    };
    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    var seq: [2048]u8 = undefined;
    var len: usize = 0;
    for (0..17) |i| {
        const piece = std.fmt.bufPrint(seq[len..], "\x1b]8;;https://example.com/{d}\x1b\\x\x1b]8;;\x1b\\", .{i}) catch return error.NoSpaceLeft;
        len += piece.len;
    }
    _ = system.write(sv[1], seq[0..len].ptr, len);
    try testing.expect(waitForWake(&nonvisual_wake_count, 1));
    _ = try driver.pollAndDrain();

    var buf: [256]u8 = undefined;
    const n = driver.copyLink(17, &buf);
    try testing.expectEqualStrings("https://example.com/16", buf[0..n]);
    try testing.expectEqual(@as(usize, 0), driver.copyLink(18, &buf));
}

test "ThreadedDriver: Mode 2026 hold does not report had_data until publish" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 200,
    };

    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    // Begin synchronized output + write cells + title so we can confirm the
    // worker actually processed the chunk while holding the frame.
    const hold_seq = "\x1b[?2026hHeldText\x1b]2;held\x07";
    _ = system.write(sv[1], hold_seq, hold_seq.len);

    var title_buf: [256:0]u8 = undefined;
    var retries: usize = 2000;
    while (retries > 0) : (retries -= 1) {
        if (std.mem.eql(u8, driver.copyTitle(&title_buf), "held")) break;
        sleepNs(1_000_000);
    }
    try testing.expectEqualStrings("held", driver.copyTitle(&title_buf));

    // Worker has read and parsed the bytes, but no frame is published yet:
    // pollAndDrain must not claim `had_data`.
    const held_ev = try driver.pollAndDrain();
    try testing.expect(!held_ev.has(.had_data));
    try testing.expect(!driver.hasNewFrame());

    // End synchronized output: frame publishes and pollAndDrain reports `had_data`.
    const release_seq = "\x1b[?2026l";
    _ = system.write(sv[1], release_seq, release_seq.len);

    var saw_data = false;
    retries = 2000;
    while (retries > 0) : (retries -= 1) {
        const ev = try driver.pollAndDrain();
        if (ev.has(.had_data)) {
            saw_data = true;
            break;
        }
        sleepNs(1_000_000);
    }
    try testing.expect(saw_data);
    try testing.expectEqual(@as(u21, 'H'), driver.getFrame().displayRow(0)[0].codepoint);
}

test "ThreadedDriver: takeClipboard handles write/read, frees >64 KiB buffer, and never blocks on terminal_mutex" {
    const gpa = testing.allocator;
    const clip_opt: Option = .{
        .max_rows = 24,
        .max_cols = 80,
        .max_scrollback = 100,
        .max_clipboard_bytes = 128 * 1024,
    };

    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
    };

    const driver = try threaded.Driver(clip_opt).create(
        gpa,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );
    defer driver.destroy();

    // Send an OSC 52 write larger than the 64 KiB retained capacity (72 KiB raw -> 96 KiB base64).
    const raw_len = 72 * 1024;
    const raw = try gpa.alloc(u8, raw_len);
    defer gpa.free(raw);
    for (raw, 0..) |*b, i| b.* = @truncate(i *% 29 +% 3);

    const b64_len = std.base64.standard.Encoder.calcSize(raw.len);
    const osc = try gpa.alloc(u8, 7 + b64_len + 1);
    defer gpa.free(osc);
    @memcpy(osc[0..7], "\x1b]52;c;");
    _ = std.base64.standard.Encoder.encode(osc[7..][0..b64_len], raw);
    osc[7 + b64_len] = 0x07;

    var sent: usize = 0;
    var retries: usize = 2000;
    while (sent < osc.len) {
        const n = system.write(sv[1], osc[sent..].ptr, osc.len - sent);
        if (n > 0) {
            sent += @intCast(n);
        } else {
            retries -= 1;
            try testing.expect(retries > 0);
            sleepNs(1_000_000);
        }
    }

    var saw_clipboard = false;
    retries = 2000;
    while (retries > 0) : (retries -= 1) {
        const ev = try driver.pollAndDrain();
        if (ev.has(.clipboard)) {
            saw_clipboard = true;
            break;
        }
        sleepNs(1_000_000);
    }
    try testing.expect(saw_clipboard);

    // Hold terminal_mutex on this thread and verify takeClipboard still completes
    // immediately without deadlocking.
    const out_buf = try gpa.create([clip_opt.max_clipboard_bytes]u8);
    defer gpa.destroy(out_buf);

    driver.terminal_mutex.lockUncancelable(testing.io);
    const taken = driver.takeClipboard(out_buf);
    driver.terminal_mutex.unlock(testing.io);

    const req = taken orelse return error.MissingClipboard;
    try testing.expect(req.write.targets.clipboard);
    try testing.expectEqualSlices(u8, raw, req.write.data);
    try testing.expectEqual(@as(usize, 0), driver.clipboard_data.capacity);
    try testing.expectEqual(@as(?root.ClipboardRequest, null), driver.takeClipboard(out_buf));
}

test "ThreadedDriver: create rolls back cleanly on allocation failure" {
    const DriverType = threaded.Driver(test_option);
    const TB = threaded.TripleBuffer(test_option);

    // Count exact allocations performed by `create` before `std.Thread.spawn`:
    // 1 for `allocator.create(Self)` plus `TripleBuffer.init`.
    var counter = testing.FailingAllocator.init(testing.allocator, .{});
    var tb: TB = try .init(counter.allocator());
    tb.deinit(counter.allocator());
    const create_allocs = 1 + counter.alloc_index;

    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
    };

    for (0..create_allocs) |fail_index| {
        var failing = testing.FailingAllocator.init(testing.allocator, .{ .fail_index = fail_index });
        try testing.expectError(
            error.OutOfMemory,
            DriverType.create(failing.allocator(), testing.io, Pty.inactive, options, latency_trace.none),
        );
    }
}

var teardown_wake_count: std.atomic.Value(u32) = .init(0);

fn onTeardownWake() void {
    _ = teardown_wake_count.fetchAdd(1, .release);
}

test "ThreadedDriver: wakeup_fn is never called after destroy returns" {
    var sv: [2]posix.fd_t = undefined;
    try pipe.openSocketPair(&sv, .{ .NONBLOCK = true });
    defer _ = system.close(sv[1]);

    teardown_wake_count.store(0, .release);
    const mock_pty: Pty = .{
        .master = sv[0],
        .pid = -1,
        .stdout_read_fd = -1,
        .error_read_fd = -1,
    };
    const options: root.Options = .{
        .theme = Theme.default,
        .sync_output_timeout_ms = 150,
        .wakeup_fn = onTeardownWake,
    };

    const driver = try threaded.Driver(test_option).create(
        testing.allocator,
        testing.io,
        mock_pty,
        options,
        latency_trace.none,
    );

    // Confirm the worker is actively waking the platform before teardown.
    _ = system.write(sv[1], "active\r\n", 8);
    try testing.expect(waitForWake(&teardown_wake_count, 1));

    // Stream output right up to destroy(); once destroy() returns, the worker
    // thread is joined and must never invoke wakeup_fn again.
    _ = system.write(sv[1], "during-teardown\r\n", 17);
    driver.destroy();

    const after_destroy = teardown_wake_count.load(.acquire);
    _ = system.write(sv[1], "after-destroy\r\n", 15);
    sleepNs(10_000_000);
    try testing.expectEqual(after_destroy, teardown_wake_count.load(.acquire));
}
