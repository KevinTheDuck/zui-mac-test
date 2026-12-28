//! What the app asks of macOS: to stay out of the way, and what computer it is on.

const std = @import("std");
const builtin = @import("builtin");

const on_mac = builtin.os.tag == .macos;

const c = struct {
    extern fn setenv(name: [*:0]const u8, value: [*:0]const u8, replace: c_int) c_int;
    extern fn CGMainDisplayID() u32;
    extern fn CGDisplayPixelsWide(display: u32) usize;
    extern fn CGDisplayPixelsHigh(display: u32) usize;
};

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
