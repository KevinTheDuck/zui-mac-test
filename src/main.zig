//! Tries ZUI on a computer by itself and writes what it saw to a folder, as a report and pictures:
//!
//!   zig build run -- <folder>
//!
//! Its window is small, in a corner, and takes no focus.
//! `run.sh` has someone else do so with one line. The report has the computer's model and the
//! system's version, and nothing else of whose it is.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const pictures = @import("pictures");
const mac = @import("mac.zig");
const ui = zui.ui;
const kit = zui.kit;

const on_mac = builtin.os.tag == .macos;

/// What was seen, told as it happens, so that it is there even if the app does not reach its end.
const Report = struct {
    file: ?*std.Io.Writer = null,
    failed: u32 = 0,

    fn say(self: *Report, comptime fmt: []const u8, args: anytype) void {
        std.debug.print(fmt ++ "\n", args);
        const w = self.file orelse return;
        w.print(fmt ++ "\n", args) catch return;
        w.flush() catch return;
    }

    fn check(self: *Report, good: bool, comptime fmt: []const u8, args: anytype) void {
        if (!good) self.failed += 1;
        self.say("{s} " ++ fmt, .{if (good) "ok  " else "FAIL"} ++ args);
    }
};

/// How often frames came.
const Frames = struct {
    took: [2048]u16 = undefined,
    len: usize = 0,
    last: ?i64 = null,

    fn add(self: *Frames, now: i64) void {
        defer self.last = now;
        const took = now - (self.last orelse return);
        if (self.len == self.took.len) return;
        self.took[self.len] = std.math.lossyCast(u16, took);
        self.len += 1;
    }

    fn tell(self: *Frames, report: *Report, name: []const u8) void {
        // The first ones wait for what is prepared only once.
        const took = self.took[@min(self.len, 10)..self.len];
        defer self.* = .{};
        if (took.len < 10) return report.check(false, "{s}: only {d} frames", .{ name, self.len });
        std.mem.sort(u16, took, {}, std.sort.asc(u16));
        var sum: u64 = 0;
        for (took) |t| sum += t;
        const middle = took[took.len / 2];
        var late: usize = 0;
        for (took) |t| late += @intFromBool(t > middle + middle / 2 + 1);
        report.say("     {s}: {d:.1} frames a second, {d} of {d} late, longest {d} ms", .{ name, @as(f64, @floatFromInt(took.len)) * 1000 / @as(f64, @floatFromInt(@max(sum, 1))), late, took.len, took[took.len - 1] });
    }
};

const Page = enum { still, dot, rows };

const Tryout = struct {
    report: *Report,

    step: usize = 0,
    page: Page = .still,
    frames: Frames = .{},
    rows: kit.List = .{},
    row_at: usize = 0,
    before: [2]f32 = .{ 0, 0 },
    busy_us: i64 = 0,

    /// What is done, and how long after it the next is.
    const Step = struct { *const fn (*Tryout, *zui.EventCx) anyerror!void, i64 };
    const steps = [_]Step{
        .{ describe, 100 },
        .{ showDot, 5000 },
        .{ showRows, 5000 },
        .{ grow, 1200 },
        .{ grown, 1000 },
        .{ rest, 4000 },
        .{ rested, 0 },
    };

    pub fn deinit(self: *Tryout, app: *zui.App) void {
        self.rows.deinit(app);
    }

    pub fn mounted(self: *Tryout, cx: *zui.EventCx) !void {
        _ = try cx.after(1000, self, next);
    }

    fn next(self: *Tryout, cx: *zui.EventCx) !void {
        if (self.step == steps.len) return cx.quit();
        const do, const wait = steps[self.step];
        self.step += 1;
        do(self, cx) catch |err| self.report.check(false, "step {d}: {t}", .{ self.step, err });
        cx.notify();
        _ = try cx.after(wait, self, next);
    }

    fn describe(self: *Tryout, cx: *zui.EventCx) !void {
        const w = cx.window.?;
        self.report.say("     window {d}x{d} at scale {d}, {t}", .{ w.size[0], w.size[1], w.scale, cx.app.appearance(cx) });
    }

    fn showDot(self: *Tryout, _: *zui.EventCx) !void {
        self.page = .dot;
    }

    fn showRows(self: *Tryout, cx: *zui.EventCx) !void {
        self.frames.tell(self.report, "motion");
        self.page = .rows;
        _ = try cx.after(0, self, scroll);
    }

    fn scroll(self: *Tryout, cx: *zui.EventCx) !void {
        if (self.page != .rows) return;
        self.row_at += 1;
        self.rows.scrollTo(self.row_at, .start);
        cx.notify();
        _ = try cx.after(0, self, scroll);
    }

    fn grow(self: *Tryout, cx: *zui.EventCx) !void {
        if (self.page == .rows) self.frames.tell(self.report, "scrolling");
        self.page = .dot;
        self.before = cx.window.?.size;
        cx.resizeWindow(.{ @intFromFloat(self.before[0] - 60), @intFromFloat(self.before[1] - 40) });
    }

    fn grown(self: *Tryout, cx: *zui.EventCx) !void {
        const now = cx.window.?.size;
        self.report.check(now[0] == self.before[0] - 60 and now[1] == self.before[1] - 40, "resized from {d}x{d} to {d}x{d}", .{ self.before[0], self.before[1], now[0], now[1] });
    }

    fn rest(self: *Tryout, _: *zui.EventCx) !void {
        self.page = .still;
        self.busy_us = used().us;
    }

    fn rested(self: *Tryout, _: *zui.EventCx) !void {
        const now = used();
        self.report.say("     at rest: {d:.1}% of a processor; at most {d} MB of memory", .{ @as(f64, @floatFromInt(now.us - self.busy_us)) / 40_000, now.mb });
    }

    pub fn render(self: *Tryout, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .style = .{ .height = .pct(100) } }).child(switch (self.page) {
            .still => ui.div(cx, .{ .style = .{ .padding = .px(16) } }).child("ZUI is being tried. This window closes by itself."),
            .dot => ui.canvas(cx, .{ .key = .of("dot"), .style = .{ .height = .pct(100) }, .a11y = .{ .role = .image, .label = "A dot that moves" } }, .on0(cx, self, dot)),
            .rows => ui.div(cx, .{ .key = .of("rows"), .style = .{ .height = .pct(100), .position = .relative } }).children(.{
                kit.list(cx, .{ .count = 100_000, .row_height = .px(30), .list = &self.rows, .label = "Rows", .style = .{ .height = .pct(100) } }, self, row),
                ui.canvas(cx, .{ .style = .{ .position = .absolute, .width = .px(1), .height = .px(1) }, .a11y = .{ .role = .image, .label = "A clock" } }, .on0(cx, self, count)),
            }),
        });
    }

    fn dot(self: *Tryout, c: *zui.Canvas) void {
        self.count(c);
        const t = @as(f32, @floatFromInt(@mod(c.now_ms, 3000))) / 3000;
        const there = 0.5 - 0.5 * @cos(t * std.math.tau);
        c.circle(.{ 30 + there * (c.width - 60), c.height / 2 }, 16, .{ .color = .accent });
    }

    fn count(self: *Tryout, c: *zui.Canvas) void {
        self.frames.add(c.now_ms);
        c.animate();
    }

    fn row(_: *Tryout, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.div(cx, .{}).child(ui.fmt(cx, "Row {d}", .{r.index + 1}));
    }
};

/// The processor's time and the most memory the app has used.
fn used() struct { us: i64, mb: u64 } {
    if (builtin.os.tag == .windows) return .{ .us = 0, .mb = 0 };
    const u = std.posix.getrusage(std.posix.rusage.SELF);
    const kept: u64 = @intCast(u.maxrss);
    return .{
        .us = (u.utime.sec + u.stime.sec) * 1_000_000 + u.utime.usec + u.stime.usec,
        // Bytes on macOS, kilobytes elsewhere.
        .mb = if (on_mac) kept >> 20 else kept >> 10,
    };
}

/// Letters of several scripts, each of which needs a font the system has.
const Letters = struct {
    pub fn render(_: *Letters, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(20), .gap = .px(10) } }).children(.{
            ui.text(cx, .{ .style = .{ .font_size = .px(28), .font_weight = 700 } }, "Large and bold"),
            "The quick brown fox jumps over the lazy dog. 0123456789",
            ui.text(cx, .{ .style = .{ .font_size = .px(12) } }, "Small text is the hardest to draw well."),
            "日本語  한국어  中文  ไทย  हिन्दी",
            "العربية  עברית  Ελληνικά  Русский",
            "😀 🎉 👩‍💻 🇯🇵 ❤️",
        });
    }
};

/// Should the app hang, the report says so and the one who runs it is not kept waiting.
fn watch(io: std.Io, report: *Report) void {
    io.sleep(.fromSeconds(120), .awake) catch return;
    report.check(false, "it did not end within two minutes", .{});
    std.process.exit(3);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.NoFolder;
    const dir = args[1];
    try std.Io.Dir.cwd().createDirPath(init.io, dir);

    var buf: [1024]u8 = undefined;
    const file = try std.Io.Dir.cwd().createFile(init.io, try std.fs.path.join(init.arena.allocator(), &.{ dir, "report.txt" }), .{});
    defer file.close(init.io);
    var writer = file.writer(init.io, &buf);
    var report: Report = .{ .file = &writer.interface };
    (try std.Thread.spawn(.{}, watch, .{ init.io, &report })).detach();

    var model: [64]u8 = undefined;
    var version: [64]u8 = undefined;
    report.say("ZUI on {t} {t} {s} {s}", .{ builtin.os.tag, builtin.cpu.arch, mac.about("kern.osproductversion", &version), mac.about("hw.model", &model) });

    if (on_mac) mac.stayBehind();
    draw(init, dir) catch |err| report.check(false, "pictures: {t}", .{err});
    window(init, &report) catch |err| report.check(false, "window: {t}", .{err});
    report.say("done, {d} failed", .{report.failed});
    if (report.failed > 0) std.process.exit(1);
}

fn draw(init: std.process.Init, dir: []const u8) !void {
    try pictures.take(init, dir, .system, null);
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Letters, .{}), .{ 460, 260 });
    defer h.deinit();
    try h.savePicture(init.io, try std.fs.path.join(init.arena.allocator(), &.{ dir, "letters.png" }), .{ .scale = 2 });
}

fn window(init: std.process.Init, report: *Report) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io, .id = "io.github.kevintheduck.zui-test" });
    defer app.destroy();
    const size: [2]u32 = .{ 300, 200 };
    try app.run(try app.view(Tryout, .{ .report = report }), .{
        .title = "Trying ZUI",
        .size = size,
        .position = mac.corner(size),
        // Hidden, it would be drawn less often.
        .always_on_top = true,
    });
}

const testing = std.testing;

test "frames are counted, and late ones told apart" {
    var f: Frames = .{};
    var now: i64 = 0;
    for (0..100) |i| {
        now += if (i == 50) 40 else 10;
        f.add(now);
    }
    var out: std.Io.Writer.Allocating = .init(testing.allocator);
    defer out.deinit();
    var report: Report = .{ .file = &out.writer };
    f.tell(&report, "motion");
    try testing.expect(std.mem.find(u8, out.written(), "1 of 89 late, longest 40 ms") != null);
    try testing.expectEqual(@as(usize, 0), f.len);
}

test "its pages show" {
    var report: Report = .{};
    const app = try zui.App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Tryout, .{ .report = &report });
    var h: zui.app.Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    for (std.enums.values(Page)) |page| {
        view.get(app).?.page = page;
        view.notify(app);
        try h.settle();
    }
}
