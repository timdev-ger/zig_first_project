const std = @import("std");
const chain = @import("chain.zig");
const Hop = chain.Hop;
const Chain = chain.Chain;
const StatusClass = chain.StatusClass;

// ── ANSI color codes ──────────────────────────────────────────────
const ESC = "\x1b[";
const RESET = ESC ++ "0m";
const BOLD = ESC ++ "1m";
const DIM = ESC ++ "2m";

const GREEN = ESC ++ "32m";
const YELLOW = ESC ++ "33m";
const RED = ESC ++ "31m";
const CYAN = ESC ++ "36m";
const MAGENTA = ESC ++ "35m";
const WHITE = ESC ++ "37m";
const GRAY = ESC ++ "90m";

const BG_GREEN = ESC ++ "42m";
const BG_YELLOW = ESC ++ "43m";
const BG_RED = ESC ++ "41m";

/// Render a single hop as part of the chain flowchart
fn renderHop(writer: anytype, hop: *const Hop, index: usize, total: usize) !void {
    const status_color = switch (hop.statusClass()) {
        .success => GREEN,
        .redirect => YELLOW,
        .client_error => RED,
        .server_error => RED,
        .unknown => GRAY,
    };

    const status_icon = switch (hop.statusClass()) {
        .success => "✓",
        .redirect => "↻",
        .client_error => "✗",
        .server_error => "✗",
        .unknown => "?",
    };

    const dir_label = switch (hop.direction) {
        .incoming => "IN ",
        .outgoing => "OUT",
    };

    const dir_color = switch (hop.direction) {
        .incoming => CYAN,
        .outgoing => MAGENTA,
    };

    // Box top
    try writer.print("  {s}┌─────────────────────────────────────────────────┐{s}\n", .{ DIM, RESET });

    // Hop header line
    try writer.print("  {s}│{s} {s}{s}[{s}]{s} {s}{s}{s} {s}{s}{s}", .{
        DIM,
        RESET,
        // status icon + color
        status_color,
        BOLD,
        status_icon,
        RESET,
        // direction
        dir_color,
        dir_label,
        RESET,
        // method + path
        BOLD,
        hop.method,
        RESET,
    });
    try writer.print(" {s}{s}{s}", .{ DIM, hop.path, RESET });

    // Pad to box width
    try writer.writeAll("\n");

    // Status + latency line
    try writer.print("  {s}│{s}   {s}HTTP {d}{s}", .{
        DIM,
        RESET,
        status_color,
        hop.status_code,
        RESET,
    });

    // Latency formatting
    const latency = hop.latency_us;
    if (latency < 1000) {
        try writer.print("  {s}⏱ {d}µs{s}", .{ GRAY, latency, RESET });
    } else if (latency < 1_000_000) {
        const ms = @as(f64, @floatFromInt(latency)) / 1000.0;
        try writer.print("  {s}⏱ {d:.1}ms{s}", .{ GRAY, ms, RESET });
    } else {
        const s = @as(f64, @floatFromInt(latency)) / 1_000_000.0;
        try writer.print("  {s}⏱ {d:.2}s{s}", .{ YELLOW, s, RESET });
    }

    try writer.writeAll("\n");

    // Error message if present
    if (hop.error_msg) |err| {
        try writer.print("  {s}│{s}   {s}{s}ERROR: {s}{s}\n", .{ DIM, RESET, RED, BOLD, err, RESET });
    }

    // Box bottom
    try writer.print("  {s}└─────────────────────────────────────────────────┘{s}\n", .{ DIM, RESET });

    // Draw connector arrow to next hop (if not last)
    if (index < total - 1) {
        try writer.print("  {s}                    │{s}\n", .{ DIM, RESET });
        try writer.print("  {s}                    ▼{s}\n", .{ DIM, RESET });
    }
}

/// Render a full chain as an ASCII flowchart
pub fn renderChain(writer: anytype, c: *const Chain) !void {
    // Chain header
    try writer.writeAll("\n");
    try writer.print("{s}{s}══════════════════════════════════════════════════════{s}\n", .{ BOLD, CYAN, RESET });
    try writer.print("{s}{s} ⚡ Chain: {s}{s}{s}\n", .{ BOLD, CYAN, c.correlation_id, RESET, "" });

    // Total latency
    const total_us = c.totalLatencyUs();
    if (total_us < 1000) {
        try writer.print("{s}    Total latency: {d}µs  |  Hops: {d}{s}\n", .{ GRAY, total_us, c.hops.items.len, RESET });
    } else {
        const ms = @as(f64, @floatFromInt(total_us)) / 1000.0;
        try writer.print("{s}    Total latency: {d:.1}ms  |  Hops: {d}{s}\n", .{ GRAY, ms, c.hops.items.len, RESET });
    }

    if (c.hasErrors()) {
        try writer.print("{s}{s}    ⚠ Chain contains errors{s}\n", .{ RED, BOLD, RESET });
    }

    try writer.print("{s}{s}══════════════════════════════════════════════════════{s}\n", .{ BOLD, CYAN, RESET });
    try writer.writeAll("\n");

    // Render each hop
    for (c.hops.items, 0..) |*hop, i| {
        try renderHop(writer, hop, i, c.hops.items.len);
    }

    try writer.writeAll("\n");
}

/// Render a live status line (single-line update)
pub fn renderStatusLine(writer: anytype, active_chains: usize, total_hops: u64, last_status: u16) !void {
    // Move cursor to beginning and clear line
    try writer.print("\r{s}K", .{ESC});

    const status_color = switch (last_status) {
        200...299 => GREEN,
        300...399 => YELLOW,
        400...499 => RED,
        500...599 => RED,
        else => WHITE,
    };

    try writer.print("{s}⚡ ZapTrace{s} │ Chains: {s}{d}{s} │ Hops: {s}{d}{s} │ Last: {s}{d}{s}", .{
        BOLD,
        RESET,
        CYAN,
        active_chains,
        RESET,
        CYAN,
        total_hops,
        RESET,
        status_color,
        last_status,
        RESET,
    });
}

/// Render the startup banner
pub fn renderBanner(writer: anytype, listen_port: u16, forward_url: []const u8, correlate_header: []const u8) !void {
    try writer.writeAll("\n");
    try writer.print("{s}{s}", .{ BOLD, CYAN });
    try writer.writeAll("  ╔══════════════════════════════════════════════════════╗\n");
    try writer.writeAll("  ║              ⚡ ZapTrace v0.1.0                     ║\n");
    try writer.writeAll("  ║        Visual Webhook Chain Debugger                ║\n");
    try writer.writeAll("  ╚══════════════════════════════════════════════════════╝\n");
    try writer.print("{s}\n", .{RESET});

    try writer.print("  {s}Listen:{s}     {s}http://127.0.0.1:{d}{s}\n", .{ DIM, RESET, GREEN, listen_port, RESET });
    try writer.print("  {s}Forward:{s}    {s}{s}{s}\n", .{ DIM, RESET, MAGENTA, forward_url, RESET });
    try writer.print("  {s}Correlate:{s}  {s}{s}{s}\n", .{ DIM, RESET, YELLOW, correlate_header, RESET });
    try writer.writeAll("\n");
    try writer.print("  {s}Waiting for webhooks...{s}\n\n", .{ DIM, RESET });
}

/// Render a mini-flowchart for a single incoming request (live mode)
pub fn renderLiveHop(writer: anytype, hop: *const Hop, chain_id: []const u8) !void {
    const status_color = switch (hop.statusClass()) {
        .success => GREEN,
        .redirect => YELLOW,
        .client_error, .server_error => RED,
        .unknown => GRAY,
    };

    const status_icon = switch (hop.statusClass()) {
        .success => "✓",
        .redirect => "↻",
        .client_error, .server_error => "✗",
        .unknown => "?",
    };

    const dir_arrow = switch (hop.direction) {
        .incoming => "→",
        .outgoing => "←",
    };

    const latency = hop.latency_us;
    var latency_buf: [32]u8 = undefined;
    const latency_str = if (latency < 1000)
        std.fmt.bufPrint(&latency_buf, "{d}µs", .{latency}) catch "?"
    else if (latency < 1_000_000)
        std.fmt.bufPrint(&latency_buf, "{d}ms", .{@divTrunc(latency, 1000)}) catch "?"
    else
        std.fmt.bufPrint(&latency_buf, "{d}s", .{@divTrunc(latency, 1_000_000)}) catch "?";

    try writer.print("  {s}[{s}]{s} {s}{s}{s} {s}{d}{s} {s}{s} {s}{s} {s}({s}){s} {s}⏱ {s}{s}\n", .{
        status_color,
        status_icon,
        RESET,
        // method
        BOLD,
        hop.method,
        RESET,
        // status
        status_color,
        hop.status_code,
        RESET,
        // direction arrow
        DIM,
        dir_arrow,
        // path
        RESET,
        hop.path,
        // chain id
        GRAY,
        chain_id,
        RESET,
        // latency
        DIM,
        latency_str,
        RESET,
    });

    if (hop.error_msg) |err| {
        try writer.print("       {s}└─ ERROR: {s}{s}\n", .{ RED, err, RESET });
    }
}
