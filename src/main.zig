const std = @import("std");
const cli = @import("cli.zig");
const proxy_mod = @import("proxy.zig");
const render = @import("render.zig");
const chain_mod = @import("chain.zig");
const diff = @import("diff.zig");
const export_mod = @import("export.zig");

pub fn main() !void {
    var gpa = std.heap.GeneralPurposeAllocator(.{}){};
    defer _ = gpa.deinit();
    const allocator = gpa.allocator();

    // Parse CLI arguments
    const config = cli.parseArgs(allocator) catch |err| switch (err) {
        error.HelpRequested => return,
        else => {
            std.debug.print("\nRun 'zaptrace --help' for usage information.\n", .{});
            std.process.exit(1);
        },
    };

    // Create and start the proxy
    var p = proxy_mod.Proxy.init(allocator, config);
    defer p.deinit();

    p.start() catch |err| {
        std.debug.print("Fatal: {s}\n", .{@errorName(err)});
        std.process.exit(1);
    };
}

// ── Tests ─────────────────────────────────────────────────────────

test "diff identical payloads" {
    const allocator = std.testing.allocator;
    const result = try diff.diffPayloads(allocator, "{\"a\":1}", "{\"a\":1}");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("(identical payloads)", result);
}

test "diff empty payloads" {
    const allocator = std.testing.allocator;
    const result = try diff.diffPayloads(allocator, "", "");
    defer allocator.free(result);
    try std.testing.expectEqualStrings("(empty payloads)", result);
}

test "chain creation and hop tracking" {
    const allocator = std.testing.allocator;
    var c = chain_mod.Chain.init("test-chain-1");
    defer c.deinit(allocator);

    try c.addHop(allocator, .{
        .id = 0,
        .timestamp_ns = 0,
        .method = "POST",
        .path = "/webhook",
        .status_code = 200,
        .latency_us = 1500,
        .request_body = "{}",
        .response_body = "{\"ok\":true}",
        .request_headers = &[_]chain_mod.Hop.Header{},
        .response_headers = &[_]chain_mod.Hop.Header{},
        .correlation_id = "test-chain-1",
        .direction = .incoming,
        .error_msg = null,
    });

    try std.testing.expectEqual(@as(usize, 1), c.hops.items.len);
    try std.testing.expectEqual(@as(i64, 1500), c.totalLatencyUs());
    try std.testing.expect(!c.hasErrors());
}

test "chain detects errors" {
    const allocator = std.testing.allocator;
    var c = chain_mod.Chain.init("err-chain");
    defer c.deinit(allocator);

    try c.addHop(allocator, .{
        .id = 0,
        .timestamp_ns = 0,
        .method = "POST",
        .path = "/webhook",
        .status_code = 500,
        .latency_us = 200,
        .request_body = "",
        .response_body = "",
        .request_headers = &[_]chain_mod.Hop.Header{},
        .response_headers = &[_]chain_mod.Hop.Header{},
        .correlation_id = "err-chain",
        .direction = .incoming,
        .error_msg = "Internal Server Error",
    });

    try std.testing.expect(c.hasErrors());
}

test "correlation engine extracts header" {
    const allocator = std.testing.allocator;
    var engine = chain_mod.CorrelationEngine.init(allocator, "x-request-id");
    defer engine.deinit();

    const headers = [_]chain_mod.Hop.Header{
        .{ .name = "Content-Type", .value = "application/json" },
        .{ .name = "x-request-id", .value = "abc-123" },
    };

    const id = engine.extractCorrelationId(&headers);
    try std.testing.expectEqualStrings("abc-123", id);
}

test "correlation engine falls back" {
    const allocator = std.testing.allocator;
    var engine = chain_mod.CorrelationEngine.init(allocator, "x-request-id");
    defer engine.deinit();

    const headers = [_]chain_mod.Hop.Header{
        .{ .name = "Content-Type", .value = "application/json" },
    };

    const id = engine.extractCorrelationId(&headers);
    try std.testing.expectEqualStrings("auto-chain", id);
}

test "diff summary for JSON objects" {
    const allocator = std.testing.allocator;
    const summary = try diff.diffSummary(allocator, "{\"a\":1,\"b\":2}", "{\"a\":1,\"c\":3}");
    defer allocator.free(summary);
    // Should indicate keys shared, added, removed
    try std.testing.expect(summary.len > 0);
}

test "pretty format body" {
    const allocator = std.testing.allocator;
    const result = try diff.prettyFormatBody(allocator, "{\"key\":\"value\"}");
    defer allocator.free(result);
    try std.testing.expect(result.len > 0);
}

test "render banner does not crash" {
    var out: std.io.Writer.Allocating = .init(std.testing.allocator);
    defer out.deinit();
    try render.renderBanner(&out.writer, 9000, "https://hooks.zapier.com/test", "x-request-id");
    try std.testing.expect(out.written().len > 0);
}

test "render chain does not crash" {
    const allocator = std.testing.allocator;
    var c = chain_mod.Chain.init("render-test");
    defer c.deinit(allocator);

    try c.addHop(allocator, .{
        .id = 0,
        .timestamp_ns = 0,
        .method = "POST",
        .path = "/hook",
        .status_code = 200,
        .latency_us = 500,
        .request_body = "",
        .response_body = "",
        .request_headers = &[_]chain_mod.Hop.Header{},
        .response_headers = &[_]chain_mod.Hop.Header{},
        .correlation_id = "render-test",
        .direction = .incoming,
        .error_msg = null,
    });

    var buf: std.io.Writer.Allocating = .init(allocator);
    defer buf.deinit();
    try render.renderChain(&buf.writer, &c);
    try std.testing.expect(buf.written().len > 0);
}
