//! What the app asks of macOS: to stay out of the way, or to be sent clicks and keys as if from
//! someone. It sends them to itself only, which needs nobody's permission.

const std = @import("std");
const builtin = @import("builtin");

const on_mac = builtin.os.tag == .macos;

const Id = *opaque {};
const Sel = *opaque {};
const Point = extern struct { x: f64, y: f64 };

const c = struct {
    extern fn objc_getClass(name: [*:0]const u8) ?Id;
    extern fn sel_registerName(name: [*:0]const u8) Sel;
    extern fn objc_msgSend() void;
    extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, replace: c_int) c_int;
    extern fn CGMainDisplayID() u32;
    extern fn CGDisplayPixelsWide(display: u32) usize;
    extern fn CGDisplayPixelsHigh(display: u32) usize;
    extern fn CGWarpMouseCursorPosition(to: Point) i32;
};

/// With the bit of the left one of its two keys.
pub const command: usize = 1 << 20 | 1 << 3;
pub const function: usize = 1 << 23;

/// Has SDL keep the app out of the Dock and never bring it to the front. To be called first.
pub fn stayBehind() void {
    _ = c.setenv("SDL_MAC_BACKGROUND_APP", "1", 1);
    _ = c.setenv("SDL_WINDOW_ACTIVATE_WHEN_SHOWN", "0", 1);
    _ = c.setenv("SDL_WINDOW_ACTIVATE_WHEN_RAISED", "0", 1);
}

/// The bottom right of the screen.
pub fn corner(size: [2]u32) @import("zui").platform.Window.Position {
    if (!on_mac) return .auto;
    const display = c.CGMainDisplayID();
    const width: i32 = @intCast(c.CGDisplayPixelsWide(display));
    const height: i32 = @intCast(c.CGDisplayPixelsHigh(display));
    return .{ .at = .{ width - @as(i32, @intCast(size[0])) - 24, height - @as(i32, @intCast(size[1])) - 110 } };
}

/// What the system tells of itself under `name`.
pub fn about(name: [:0]const u8, buf: []u8) []const u8 {
    if (!on_mac) return "";
    var len: usize = buf.len;
    if (std.c.sysctlbyname(name, buf.ptr, &len, null, 0) != 0) return "";
    return std.mem.sliceTo(buf[0..len], 0);
}

fn send(comptime F: type, to: Id, name: [*:0]const u8, args: anytype) @typeInfo(F).@"fn".return_type.? {
    return @call(.auto, @as(*const F, @ptrCast(&c.objc_msgSend)), .{ to, c.sel_registerName(name) } ++ args);
}

fn app() !Id {
    return send(fn (Id, Sel) callconv(.c) ?Id, c.objc_getClass("NSApplication") orelse return error.NoApp, "sharedApplication", .{}) orelse error.NoApp;
}

fn front() !Id {
    return send(fn (Id, Sel) callconv(.c) ?Id, try app(), "keyWindow", .{}) orelse error.NotInFront;
}

fn numberOf(window: Id) isize {
    return send(fn (Id, Sel) callconv(.c) isize, window, "windowNumber", .{});
}

fn string(s: [:0]const u8) !Id {
    return send(fn (Id, Sel, [*:0]const u8) callconv(.c) ?Id, c.objc_getClass("NSString").?, "stringWithUTF8String:", .{s.ptr}) orelse error.NoString;
}

fn post(event: ?Id) !void {
    send(fn (Id, Sel, Id, bool) callconv(.c) void, try app(), "postEvent:atStart:", .{ event orelse return error.NoEvent, false });
}

const Kind = enum(usize) { down = 10, up = 11, modifiers = 12 };

/// Presses and releases a key of the window in front, with the Command key held if it is in `mods`.
pub fn key(chars: [:0]const u8, code: u16, mods: usize) !void {
    if (!on_mac) return error.Unsupported;
    const left_command = 55;
    const with_command = mods & command == command;
    // A keyboard tells of Command by itself, which is where SDL has it from.
    if (with_command) try postKey(.modifiers, "", left_command, mods);
    try postKey(.down, chars, code, mods);
    try postKey(.up, chars, code, mods);
    if (with_command) try postKey(.modifiers, "", left_command, 0);
}

fn postKey(kind: Kind, chars: [:0]const u8, code: u16, mods: usize) !void {
    const window = try front();
    const text = try string(chars);
    const none: ?Id = null;
    try post(send(
        fn (Id, Sel, usize, Point, usize, f64, isize, ?Id, Id, Id, bool, u16) callconv(.c) ?Id,
        c.objc_getClass("NSEvent").?,
        "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
        .{ @backingInt(kind), Point{ .x = 0, .y = 0 }, mods, now(), numberOf(window), none, text, text, false, code },
    ));
}

/// Where the system has the window in front, with its title bar, and the screen it is on.
pub fn frame() ![]const u8 {
    if (!on_mac) return error.Unsupported;
    const s = send(fn (Id, Sel) callconv(.c) ?Id, try front(), "stringWithSavedFrame", .{}) orelse return error.NoFrame;
    return std.mem.span(send(fn (Id, Sel) callconv(.c) ?[*:0]const u8, s, "UTF8String", .{}) orelse return error.NoFrame);
}

/// Clicks at `at` in the window in front, from the top left of its content, which is `height` high.
pub fn click(at: [2]f64, height: f64) !void {
    if (!on_mac) return error.Unsupported;
    const window = try front();
    const none: ?Id = null;
    // The system counts from the bottom.
    const inside: Point = .{ .x = at[0], .y = height - at[1] };
    const there = send(fn (Id, Sel, Point) callconv(.c) Point, window, "convertPointToScreen:", .{inside});
    // On macOS 26 SDL asks where the cursor is.
    _ = c.CGWarpMouseCursorPosition(.{ .x = there.x, .y = @as(f64, @floatFromInt(c.CGDisplayPixelsHigh(c.CGMainDisplayID()))) - there.y });
    for ([_]usize{ 5, 1, 2 }, [_]f32{ 0, 1, 0 }) |kind, pressure| try post(send(
        fn (Id, Sel, usize, Point, usize, f64, isize, ?Id, isize, isize, f32) callconv(.c) ?Id,
        c.objc_getClass("NSEvent").?,
        "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
        .{ kind, inside, @as(usize, 0), now(), numberOf(window), none, @as(isize, 0), @as(isize, 1), pressure },
    ));
}

fn now() f64 {
    const info = send(fn (Id, Sel) callconv(.c) ?Id, c.objc_getClass("NSProcessInfo").?, "processInfo", .{}) orelse return 0;
    return send(fn (Id, Sel) callconv(.c) f64, info, "systemUptime", .{});
}
