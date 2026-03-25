const std = @import("std");
const chain_mod = @import("chain.zig");
const Chain = chain_mod.Chain;
const Hop = chain_mod.Hop;

/// Export all captured chains as a JSON trace file
pub fn exportTraces(allocator: std.mem.Allocator, chains: []const Chain, path: []const u8) !void {
    const file = try std.fs.cwd().createFile(path, .{});
    defer file.close();

    // Build JSON string in memory using Writer.Allocating
    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const w = &out.writer;

    try w.writeAll("{\n");
    try w.writeAll("  \"zaptrace_version\": \"0.1.0\",\n");
    try w.print("  \"exported_at\": {d},\n", .{std.time.timestamp()});
    try w.print("  \"chain_count\": {d},\n", .{chains.len});
    try w.writeAll("  \"chains\": [\n");

    for (chains, 0..) |c, ci| {
        try w.writeAll("    {\n");
        try w.print("      \"correlation_id\": \"{s}\",\n", .{c.correlation_id});
        try w.print("      \"hop_count\": {d},\n", .{c.hops.items.len});
        try w.print("      \"total_latency_us\": {d},\n", .{c.totalLatencyUs()});
        try w.print("      \"has_errors\": {s},\n", .{if (c.hasErrors()) "true" else "false"});
        try w.writeAll("      \"hops\": [\n");

        for (c.hops.items, 0..) |hop, hi| {
            try w.writeAll("        {\n");
            try w.print("          \"id\": {d},\n", .{hop.id});
            try w.print("          \"timestamp_ns\": {d},\n", .{hop.timestamp_ns});
            try w.print("          \"method\": \"{s}\",\n", .{hop.method});
            try w.print("          \"path\": \"{s}\",\n", .{hop.path});
            try w.print("          \"status_code\": {d},\n", .{hop.status_code});
            try w.print("          \"latency_us\": {d},\n", .{hop.latency_us});
            try w.print("          \"direction\": \"{s}\",\n", .{@tagName(hop.direction)});

            // Bodies (escape quotes minimally)
            try w.writeAll("          \"request_body\": ");
            try writeJsonString(w, hop.request_body);
            try w.writeAll(",\n");

            try w.writeAll("          \"response_body\": ");
            try writeJsonString(w, hop.response_body);
            try w.writeAll(",\n");

            // Request headers
            try w.writeAll("          \"request_headers\": {");
            for (hop.request_headers, 0..) |h, j| {
                if (j > 0) try w.writeAll(", ");
                try w.print("\"{s}\": \"{s}\"", .{ h.name, h.value });
            }
            try w.writeAll("},\n");

            // Response headers
            try w.writeAll("          \"response_headers\": {");
            for (hop.response_headers, 0..) |h, j| {
                if (j > 0) try w.writeAll(", ");
                try w.print("\"{s}\": \"{s}\"", .{ h.name, h.value });
            }
            try w.writeAll("}");

            if (hop.error_msg) |err| {
                try w.print(",\n          \"error\": \"{s}\"", .{err});
            }

            try w.writeAll("\n        }");
            if (hi < c.hops.items.len - 1) try w.writeAll(",");
            try w.writeAll("\n");
        }

        try w.writeAll("      ]\n");
        try w.writeAll("    }");
        if (ci < chains.len - 1) try w.writeAll(",");
        try w.writeAll("\n");
    }

    try w.writeAll("  ]\n");
    try w.writeAll("}\n");

    // Write to file
    try file.writeAll(out.written());
}

fn writeJsonString(w: *std.io.Writer, s: []const u8) !void {
    if (s.len == 0) {
        try w.writeAll("\"\"");
        return;
    }
    try w.writeAll("\"");
    for (s) |c| {
        switch (c) {
            '"' => try w.writeAll("\\\""),
            '\\' => try w.writeAll("\\\\"),
            '\n' => try w.writeAll("\\n"),
            '\r' => try w.writeAll("\\r"),
            '\t' => try w.writeAll("\\t"),
            else => {
                const buf = [_]u8{c};
                try w.writeAll(&buf);
            },
        }
    }
    try w.writeAll("\"");
}

/// Build a trace summary string for console output
pub fn traceSummary(allocator: std.mem.Allocator, chains: []const Chain) ![]const u8 {
    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const w = &out.writer;

    try w.print("Exported {d} chain(s):\n", .{chains.len});

    for (chains, 0..) |c, i| {
        const status = if (c.hasErrors()) "ERRORS" else "OK";
        try w.print("  [{d}] {s} — {d} hops, {d}µs total — {s}\n", .{
            i + 1,
            c.correlation_id,
            c.hops.items.len,
            c.totalLatencyUs(),
            status,
        });
    }

    return try out.toOwnedSlice();
}
