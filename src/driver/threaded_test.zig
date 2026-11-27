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
