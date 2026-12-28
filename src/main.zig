//! Tries ZUI on a computer by itself and writes what it saw to a folder, as a report and pictures:
//!
//!   zig build run -- <folder>              # a small window in a corner that takes no focus
//!   zig build run -- <folder> --take-over  # clicks, types and fills the screen as well
//!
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

const Picked = struct {};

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

const Page = enum { still, dot, rows, controls };

const Tryout = struct {
    report: *Report,
    take_over: bool,

    step: usize = 0,
    page: Page = .still,
    frames: Frames = .{},
    rows: kit.List = .{},
    row_at: usize = 0,
    clicks: u32 = 0,
    picks: u32 = 0,
    items: u32 = 0,
    line: zui.TextField = .{},
    before: [2]f32 = .{ 0, 0 },
    busy_us: i64 = 0,
    second: struct { renders: u32 = 0, size: [2]f32 = .{ 0, 0 }, gone: bool = false } = .{},

    /// What is done, and how long after it the next is.
    const Step = struct { *const fn (*Tryout, *zui.EventCx) anyerror!void, i64 };
    const quiet = [_]Step{
        .{ describe, 100 },
        .{ showDot, 5000 },
        .{ showRows, 5000 },
        .{ grow, 1200 },
        .{ grown, 1000 },
        .{ rest, 4000 },
        .{ rested, 0 },
    };
    const loud = [_]Step{
        .{ describe, 100 },
        .{ showDot, 5000 },
        .{ showRows, 5000 },
        .{ showControls, 1000 },
        .{ clickButton, 1000 },
        .{ clickField, 1000 },
        .{ typeWord, 1000 },
        .{ typeShortcut, 1000 },
        .{ copy, 1000 },
        .{ paste, 1000 },
        .{ pasted, 100 },
        .{ clickMenu, 1000 },
        .{ typeDown, 500 },
        .{ typeEnter, 1000 },
        .{ typed, 100 },
        .{ grow, 1200 },
        .{ grown, 100 },
        .{ fill, 4000 },
        .{ filled, 4000 },
        .{ unfilled, 100 },
        // Once more, from the size it came back with.
        .{ fill, 4000 },
        .{ filled, 4000 },
        .{ unfilled, 100 },
        .{ grow, 1200 },
        .{ grown, 100 },
        .{ openSecond, 2000 },
        .{ secondShown, 2500 },
        .{ secondGone, 100 },
        .{ minimize, 2500 },
        .{ minimized, 2500 },
        .{ raised, 100 },
        .{ maximize, 2500 },
        .{ maximized, 2500 },
        .{ unmaximized, 100 },
        .{ darken, 2500 },
        .{ lighten, 1000 },
        .{ rest, 4000 },
        .{ rested, 0 },
    };

    pub fn deinit(self: *Tryout, app: *zui.App) void {
        self.rows.deinit(app);
        self.line.deinit(app);
    }

    pub fn mounted(self: *Tryout, cx: *zui.EventCx) !void {
        _ = try cx.after(1000, self, next);
    }

    fn next(self: *Tryout, cx: *zui.EventCx) !void {
        const steps: []const Step = if (self.take_over) &loud else &quiet;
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

    fn showControls(self: *Tryout, _: *zui.EventCx) !void {
        self.frames.tell(self.report, "scrolling");
        self.page = .controls;
    }

    fn clickButton(_: *Tryout, cx: *zui.EventCx) !void {
        try mac.click(.{ 80, 40 }, cx.window.?.size[1]);
    }

    fn clickField(_: *Tryout, cx: *zui.EventCx) !void {
        try mac.click(.{ 80, 100 }, cx.window.?.size[1]);
    }

    fn typeWord(_: *Tryout, _: *zui.EventCx) !void {
        for ("zui", [_]u16{ 6, 32, 34 }) |letter, code| try mac.key(&.{letter}, code, 0);
    }

    fn typeShortcut(_: *Tryout, _: *zui.EventCx) !void {
        try mac.key("t", 17, mac.command);
    }

    fn copy(self: *Tryout, _: *zui.EventCx) !void {
        self.report.check(std.mem.eql(u8, self.line.text(), "zui"), "a field has \"{s}\"", .{self.line.text()});
        try mac.key("a", 0, mac.command);
        try mac.key("c", 8, mac.command);
    }

    fn paste(self: *Tryout, cx: *zui.EventCx) !void {
        const copied = try cx.clipboardText(cx.app.gpa);
        defer cx.app.gpa.free(copied);
        self.report.check(std.mem.eql(u8, copied, "zui"), "copied \"{s}\"", .{copied});
        try cx.setClipboardText("mac");
        try mac.key("v", 9, mac.command);
    }

    fn pasted(self: *Tryout, _: *zui.EventCx) !void {
        self.report.check(std.mem.eql(u8, self.line.text(), "mac"), "pasted over it, the field has \"{s}\"", .{self.line.text()});
    }

    fn clickMenu(_: *Tryout, cx: *zui.EventCx) !void {
        try mac.click(.{ 80, 160 }, cx.window.?.size[1]);
    }

    fn typeDown(_: *Tryout, _: *zui.EventCx) !void {
        try mac.key("\u{F701}", 125, mac.function);
    }

    fn typeEnter(_: *Tryout, _: *zui.EventCx) !void {
        try mac.key("\r", 36, 0);
    }

    fn typed(self: *Tryout, _: *zui.EventCx) !void {
        self.report.check(self.clicks == 1, "a button was clicked {d} times", .{self.clicks});
        self.report.check(self.picks == 1, "a shortcut of the menu bar worked {d} times", .{self.picks});
        self.report.check(self.items == 1, "an item of a menu was chosen {d} times", .{self.items});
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
        self.before = now;
    }

    fn fill(self: *Tryout, cx: *zui.EventCx) !void {
        self.before = cx.window.?.size;
        self.tellFrame("before the full screen");
        cx.setFullScreen(true);
    }

    fn filled(self: *Tryout, cx: *zui.EventCx) !void {
        const now = cx.window.?.size;
        self.report.check(now[0] > self.before[0] and now[1] > self.before[1], "full screen is {d}x{d}", .{ now[0], now[1] });
        cx.setFullScreen(false);
    }

    fn unfilled(self: *Tryout, cx: *zui.EventCx) !void {
        const now = cx.window.?.size;
        self.report.check(now[0] == self.before[0] and now[1] == self.before[1], "back from {d}x{d} is {d}x{d}", .{ self.before[0], self.before[1], now[0], now[1] });
        self.tellFrame("after it");
    }

    fn tellFrame(self: *Tryout, when: []const u8) void {
        self.report.say("     {s} the system has the window at {s}", .{ when, mac.frame() catch |err| @errorName(err) });
    }

    fn openSecond(self: *Tryout, cx: *zui.EventCx) !void {
        _ = try cx.openWindow(Second, .{ .of = self }, .{ .title = "A second window", .size = .{ 460, 260 } });
    }

    fn secondShown(self: *Tryout, _: *zui.EventCx) !void {
        const s = self.second;
        self.report.check(s.renders > 0 and !s.gone and s.size[0] == 460 and s.size[1] == 260, "a second window is {d}x{d}", .{ s.size[0], s.size[1] });
    }

    fn secondGone(self: *Tryout, _: *zui.EventCx) !void {
        self.report.check(self.second.gone, "the second window closed", .{});
    }

    fn minimize(_: *Tryout, cx: *zui.EventCx) !void {
        cx.minimizeWindow();
    }

    fn minimized(self: *Tryout, cx: *zui.EventCx) !void {
        self.report.check(!cx.window.?.visible, "the window was minimized", .{});
        cx.raiseWindow();
    }

    fn raised(self: *Tryout, cx: *zui.EventCx) !void {
        self.report.check(cx.window.?.visible, "the window came back", .{});
    }

    fn maximize(self: *Tryout, cx: *zui.EventCx) !void {
        self.before = cx.window.?.size;
        cx.toggleMaximize();
    }

    fn maximized(self: *Tryout, cx: *zui.EventCx) !void {
        const now = cx.window.?.size;
        self.report.check(now[0] > self.before[0] and now[1] > self.before[1], "maximized is {d}x{d}", .{ now[0], now[1] });
        cx.toggleMaximize();
    }

    fn unmaximized(self: *Tryout, cx: *zui.EventCx) !void {
        const now = cx.window.?.size;
        self.report.check(now[0] == self.before[0] and now[1] == self.before[1], "back from {d}x{d} is {d}x{d}", .{ self.before[0], self.before[1], now[0], now[1] });
    }

    fn darken(self: *Tryout, cx: *zui.EventCx) !void {
        self.page = .controls;
        cx.setScheme(.dark);
    }

    fn lighten(self: *Tryout, cx: *zui.EventCx) !void {
        self.report.check(cx.app.appearance(cx) == .dark, "it turned dark", .{});
        cx.setScheme(.system);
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
        return ui.div(cx, .{ .actions = &.{.on0(cx, self, picked)}, .style = .{ .height = .pct(100) } }).child(switch (self.page) {
            .still => ui.div(cx, .{ .style = .{ .padding = .px(16) } }).child("ZUI is being tried. This window closes by itself."),
            .dot => ui.canvas(cx, .{ .key = .of("dot"), .style = .{ .height = .pct(100) }, .a11y = .{ .role = .image, .label = "A dot that moves" } }, .on0(cx, self, dot)),
            .rows => ui.div(cx, .{ .key = .of("rows"), .style = .{ .height = .pct(100), .position = .relative } }).children(.{
                kit.list(cx, .{ .count = 100_000, .row_height = .px(30), .list = &self.rows, .label = "Rows", .style = .{ .height = .pct(100) } }, self, row),
                ui.canvas(cx, .{ .style = .{ .position = .absolute, .width = .px(1), .height = .px(1) }, .a11y = .{ .role = .image, .label = "A clock" } }, .on0(cx, self, count)),
            }),
            .controls => ui.div(cx, .{ .key = .of("controls") }).children(.{
                at(cx, 24, kit.button(cx, .{ .text = "A button to click", .on_click = .on0(cx, self, clicked) })),
                at(cx, 84, ui.input(cx, .{ .placeholder = "A field", .style = .{ .width = .px(200), .height = .px(32) } }, &self.line)),
                at(cx, 144, kit.menuButton(cx, .{ .button = .{ .text = "A menu to open" }, .items = &.{.{ .text = "An item", .on_click = .on0(cx, self, chosen) }} })),
            }),
        });
    }

    fn at(cx: *zui.RenderCx, top: f32, el: *zui.Element) *zui.Element {
        return ui.div(cx, .{ .style = .{ .position = .absolute, .inset = .{ .left = .px(24), .top = .px(top) } } }).child(el);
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

    fn clicked(self: *Tryout, _: *zui.EventCx) void {
        self.clicks += 1;
    }

    fn chosen(self: *Tryout, _: *zui.EventCx) void {
        self.items += 1;
    }

    fn picked(self: *Tryout, _: *zui.EventCx, _: *const Picked) void {
        self.picks += 1;
    }
};

/// A window that closes by itself.
const Second = struct {
    of: *Tryout,

    pub fn mounted(self: *Second, cx: *zui.EventCx) !void {
        _ = try cx.after(3000, self, close);
    }

    pub fn deinit(self: *Second, _: *zui.App) void {
        self.of.second.gone = true;
    }

    fn close(_: *Second, cx: *zui.EventCx) void {
        cx.closeWindow();
    }

    pub fn render(self: *Second, cx: *zui.RenderCx) *zui.Element {
        self.of.second.renders += 1;
        self.of.second.size = cx.windowSize();
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child("A second window");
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
    const take_over = args.len > 2 and std.mem.eql(u8, args[2], "--take-over");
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

    if (on_mac and !take_over) mac.stayBehind();
    draw(init, dir) catch |err| report.check(false, "pictures: {t}", .{err});
    window(init, &report, take_over) catch |err| report.check(false, "window: {t}", .{err});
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

fn window(init: std.process.Init, report: *Report, take_over: bool) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io, .id = "io.github.kevintheduck.zui-test" });
    defer app.destroy();
    try app.keymap.bind("primary-t", .of(Picked{}), "");
    try app.setMenus(&.{.{ .text = "Test", .items = &.{.{ .text = "Say hello", .action = .of(Picked{}) }} }});
    const size: [2]u32 = if (take_over) .{ 640, 480 } else .{ 300, 200 };
    try app.run(try app.view(Tryout, .{ .report = report, .take_over = take_over and on_mac }), .{
        .title = "Trying ZUI",
        .size = size,
        .position = if (take_over) .auto else mac.corner(size),
        // Hidden, it would be drawn less often.
        .always_on_top = !take_over,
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

test "its pages show, and the menu's shortcut arrives" {
    var report: Report = .{};
    const app = try zui.App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("primary-t", .of(Picked{}), "");
    const view = try app.view(Tryout, .{ .report = &report, .take_over = true });
    var h: zui.app.Headless = .init(app, view, .{ 640, 480 });
    defer h.deinit();
    const self = view.get(app).?;
    for (std.enums.values(Page)) |page| {
        self.page = page;
        view.notify(app);
        try h.settle();
    }
    // Where the steps click.
    try h.click(80, 40);
    try h.click(80, 100);
    try h.textInput("zui");
    try h.press("primary-t");
    try h.click(80, 160);
    try h.press("down enter");
    try testing.expectEqual(@as(u32, 1), self.clicks);
    try testing.expectEqualStrings("zui", self.line.text());
    try testing.expectEqual(@as(u32, 1), self.picks);
    try testing.expectEqual(@as(u32, 1), self.items);
}
