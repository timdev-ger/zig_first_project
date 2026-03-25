const std = @import("std");

/// Compute a simple line-based diff between two JSON payloads.
/// Returns a list of diff lines with +/- prefixes and ANSI coloring.
pub fn diffPayloads(allocator: std.mem.Allocator, incoming: []const u8, outgoing: []const u8) ![]const u8 {
    if (incoming.len == 0 and outgoing.len == 0) {
        return try allocator.dupe(u8, "(empty payloads)");
    }

    if (std.mem.eql(u8, incoming, outgoing)) {
        return try allocator.dupe(u8, "(identical payloads)");
    }

    var out: std.io.Writer.Allocating = .init(allocator);
    defer out.deinit();
    const w = &out.writer;

    // Pretty-print and split into lines for comparison
    const in_lines = splitLines(incoming);
    const out_lines = splitLines(outgoing);

    try w.writeAll("\x1b[90m    ┌── Payload Diff ──────────────────────────\x1b[0m\n");

    var in_idx: usize = 0;
    var out_idx: usize = 0;

    while (in_idx < in_lines.len or out_idx < out_lines.len) {
        const in_line = if (in_idx < in_lines.len) in_lines[in_idx] else null;
        const out_line = if (out_idx < out_lines.len) out_lines[out_idx] else null;

        if (in_line != null and out_line != null and std.mem.eql(u8, in_line.?, out_line.?)) {
            // Same line
            try w.print("\x1b[90m    │\x1b[0m   {s}\n", .{in_line.?});
            in_idx += 1;
            out_idx += 1;
        } else {
            if (in_line) |line| {
                try w.print("\x1b[90m    │\x1b[31m - {s}\x1b[0m\n", .{line});
                in_idx += 1;
            }
            if (out_line) |line| {
                try w.print("\x1b[90m    │\x1b[32m + {s}\x1b[0m\n", .{line});
                out_idx += 1;
            }
        }
    }

    try w.writeAll("\x1b[90m    └───────────────────────────────────────────\x1b[0m\n");

    return try out.toOwnedSlice();
}

/// Split a byte slice into lines, returning a slice of slices.
/// Uses a static buffer for simplicity in the MVP.
fn splitLines(data: []const u8) []const []const u8 {
    // Static line buffer — max 256 lines for diff display
    const S = struct {
        var lines: [256][]const u8 = undefined;
    };
    var count: usize = 0;
    var start: usize = 0;

    for (data, 0..) |c, i| {
        if (c == '\n') {
            if (count < S.lines.len) {
                S.lines[count] = data[start..i];
                count += 1;
            }
            start = i + 1;
        }
    }

    // Last line without trailing newline
    if (start < data.len and count < S.lines.len) {
        S.lines[count] = data[start..];
        count += 1;
    }

    return S.lines[0..count];
}

/// Format a JSON body with basic indentation for display.
/// If the body is not valid JSON, returns it as-is.
pub fn prettyFormatBody(allocator: std.mem.Allocator, body: []const u8) ![]const u8 {
    if (body.len == 0) return try allocator.dupe(u8, "(empty)");

    // Try to parse as JSON for pretty printing
    const parsed = std.json.parseFromSlice(std.json.Value, allocator, body, .{}) catch {
        // Not JSON, return as-is (truncated if needed)
        const max_len: usize = 500;
        if (body.len > max_len) {
            var buf = try allocator.alloc(u8, max_len + 20);
            @memcpy(buf[0..max_len], body[0..max_len]);
            const suffix = "... (truncated)";
            @memcpy(buf[max_len .. max_len + suffix.len], suffix);
            return buf[0 .. max_len + suffix.len];
        }
        return try allocator.dupe(u8, body);
    };
    defer parsed.deinit();

    // Use Stringify.valueAlloc for pretty-printing
    const result = std.json.Stringify.valueAlloc(allocator, parsed.value, .{ .whitespace = .indent_2 }) catch {
        return try allocator.dupe(u8, body);
    };
    return result;
}

/// Compute a summary of differences between two payloads.
/// Returns a human-readable string like "3 keys shared, 1 added, 0 removed"
pub fn diffSummary(allocator: std.mem.Allocator, incoming: []const u8, outgoing: []const u8) ![]const u8 {
    if (std.mem.eql(u8, incoming, outgoing)) {
        return try allocator.dupe(u8, "no changes");
    }

    // Try JSON object diff
    const in_parsed = std.json.parseFromSlice(std.json.Value, allocator, incoming, .{}) catch {
        return try allocator.dupe(u8, "payload modified (non-JSON)");
    };
    defer in_parsed.deinit();

    const out_parsed = std.json.parseFromSlice(std.json.Value, allocator, outgoing, .{}) catch {
        return try allocator.dupe(u8, "payload modified (non-JSON)");
    };
    defer out_parsed.deinit();

    // Count differences for top-level object keys
    if (in_parsed.value == .object and out_parsed.value == .object) {
        var changed: usize = 0;
        var added: usize = 0;
        var removed: usize = 0;

        var in_iter = in_parsed.value.object.iterator();
        while (in_iter.next()) |entry| {
            if (out_parsed.value.object.get(entry.key_ptr.*)) |_| {
                changed += 1;
            } else {
                removed += 1;
            }
        }

        var out_iter = out_parsed.value.object.iterator();
        while (out_iter.next()) |entry| {
            if (in_parsed.value.object.get(entry.key_ptr.*) == null) {
                added += 1;
            }
        }

        var buf: [128]u8 = undefined;
        const msg = std.fmt.bufPrint(&buf, "{d} keys shared, {d} added, {d} removed", .{ changed, added, removed }) catch "diff error";
        return try allocator.dupe(u8, msg);
    }

    return try allocator.dupe(u8, "payload modified");
}
