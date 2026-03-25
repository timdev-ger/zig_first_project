const std = @import("std");
const chain_mod = @import("chain.zig");
const render = @import("render.zig");
const diff = @import("diff.zig");
const export_mod = @import("export.zig");
const cli = @import("cli.zig");
const Hop = chain_mod.Hop;
const Chain = chain_mod.Chain;
const CorrelationEngine = chain_mod.CorrelationEngine;

pub const Proxy = struct {
    allocator: std.mem.Allocator,
    config: cli.Config,
    engine: CorrelationEngine,
    server: ?std.net.Server,
    total_hops: u64,
    last_status: u16,

    pub fn init(allocator: std.mem.Allocator, config: cli.Config) Proxy {
        return .{
            .allocator = allocator,
            .config = config,
            .engine = CorrelationEngine.init(allocator, config.correlate_header),
            .server = null,
            .total_hops = 0,
            .last_status = 0,
        };
    }

    pub fn start(self: *Proxy) !void {
        // Print startup banner
        {
            var out: std.io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            try render.renderBanner(&out.writer, self.config.listen_port, self.config.forward_url, self.config.correlate_header);
            std.debug.print("{s}", .{out.written()});
        }

        // Bind listener
        const address = std.net.Address.parseIp4(self.config.listen_host, self.config.listen_port) catch {
            std.debug.print("Failed to parse listen address {s}:{d}\n", .{ self.config.listen_host, self.config.listen_port });
            return;
        };

        self.server = std.net.Address.listen(address, .{
            .reuse_address = true,
        }) catch |err| {
            std.debug.print("Failed to bind to port {d}: {s}\n", .{ self.config.listen_port, @errorName(err) });
            return;
        };

        std.debug.print("  \x1b[32m✓ Listening on http://{s}:{d}\x1b[0m\n\n", .{ self.config.listen_host, self.config.listen_port });

        // Accept loop
        while (true) {
            const conn = self.server.?.accept() catch |err| {
                std.debug.print("  \x1b[31mAccept error: {s}\x1b[0m\n", .{@errorName(err)});
                continue;
            };

            self.handleConnection(conn) catch |err| {
                std.debug.print("  \x1b[31mHandler error: {s}\x1b[0m\n", .{@errorName(err)});
            };
        }
    }

    fn handleConnection(self: *Proxy, conn: std.net.Server.Connection) !void {
        defer conn.stream.close();

        const start_time = std.time.microTimestamp();

        // Read the incoming request
        var recv_buf: [8192]u8 = undefined;
        const bytes_read = conn.stream.read(&recv_buf) catch |err| {
            std.debug.print("  \x1b[31mRead error: {s}\x1b[0m\n", .{@errorName(err)});
            return;
        };

        if (bytes_read == 0) return;

        const raw_request = recv_buf[0..bytes_read];

        // Parse the request line and headers
        const parsed = parseRawRequest(raw_request) catch {
            try sendErrorResponse(conn.stream, 400, "Bad Request");
            return;
        };

        // Extract correlation info from headers
        const correlation_id = self.engine.extractCorrelationId(parsed.headers);

        // Record incoming hop
        const incoming_hop = Hop{
            .id = self.engine.nextHopId(),
            .timestamp_ns = std.time.nanoTimestamp(),
            .method = parsed.method,
            .path = parsed.path,
            .status_code = 0,
            .latency_us = 0,
            .request_body = parsed.body,
            .response_body = "",
            .request_headers = parsed.headers,
            .response_headers = &[_]Hop.Header{},
            .correlation_id = correlation_id,
            .direction = .incoming,
            .error_msg = null,
        };

        // Forward the request to the target
        const forward_result = self.forwardRequest(parsed) catch |err| {
            const elapsed = std.time.microTimestamp() - start_time;

            var error_hop = incoming_hop;
            error_hop.status_code = 502;
            error_hop.latency_us = elapsed;
            error_hop.error_msg = @errorName(err);

            // Add to chain
            const c = try self.engine.getOrCreateChain(correlation_id);
            try c.addHop(self.allocator, error_hop);

            self.total_hops += 1;
            self.last_status = 502;

            // Render error hop
            {
                var out: std.io.Writer.Allocating = .init(self.allocator);
                defer out.deinit();
                try render.renderLiveHop(&out.writer, &error_hop, correlation_id);
                std.debug.print("{s}", .{out.written()});
            }

            try sendErrorResponse(conn.stream, 502, "Bad Gateway");
            return;
        };

        const elapsed = std.time.microTimestamp() - start_time;

        // Build completed hop
        var completed_hop = incoming_hop;
        completed_hop.status_code = forward_result.status_code;
        completed_hop.latency_us = elapsed;
        completed_hop.response_body = forward_result.body;

        // Add to chain
        const c = try self.engine.getOrCreateChain(correlation_id);
        try c.addHop(self.allocator, completed_hop);

        self.total_hops += 1;
        self.last_status = forward_result.status_code;

        // Render live hop
        {
            var out: std.io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            try render.renderLiveHop(&out.writer, &completed_hop, correlation_id);
            std.debug.print("{s}", .{out.written()});
        }

        // Show diff if verbose and bodies differ
        if (self.config.verbose and parsed.body.len > 0 and forward_result.body.len > 0) {
            const diff_text = try diff.diffPayloads(self.allocator, parsed.body, forward_result.body);
            defer self.allocator.free(diff_text);
            std.debug.print("{s}", .{diff_text});
        }

        // Send the upstream response back to the original caller
        try sendRawResponse(conn.stream, forward_result.status_code, forward_result.body);

        // If we have 2+ hops in the chain, render the full chain
        if (c.hops.items.len >= 2) {
            var out: std.io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            try render.renderChain(&out.writer, c);
            std.debug.print("{s}", .{out.written()});
        }

        // Status line
        var chain_iter = self.engine.chains.iterator();
        var chain_count: usize = 0;
        while (chain_iter.next()) |_| {
            chain_count += 1;
        }
        {
            var out: std.io.Writer.Allocating = .init(self.allocator);
            defer out.deinit();
            try render.renderStatusLine(&out.writer, chain_count, self.total_hops, self.last_status);
            std.debug.print("{s}\n", .{out.written()});
        }
    }

    const ForwardResult = struct {
        status_code: u16,
        body: []const u8,
    };

    fn forwardRequest(self: *Proxy, parsed: ParsedRequest) !ForwardResult {
        var client = std.http.Client{ .allocator = self.allocator };
        defer client.deinit();

        // Build extra headers
        var extra_headers_buf: [16]std.http.Header = undefined;
        var extra_count: usize = 0;

        for (parsed.headers) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, "content-type") or
                std.ascii.eqlIgnoreCase(h.name, self.config.correlate_header) or
                std.ascii.eqlIgnoreCase(h.name, "accept") or
                std.ascii.eqlIgnoreCase(h.name, "authorization") or
                std.ascii.eqlIgnoreCase(h.name, "user-agent"))
            {
                if (extra_count < extra_headers_buf.len) {
                    extra_headers_buf[extra_count] = .{
                        .name = h.name,
                        .value = h.value,
                    };
                    extra_count += 1;
                }
            }
        }

        // Determine method
        const method: std.http.Method = if (std.mem.eql(u8, parsed.method, "GET"))
            .GET
        else if (std.mem.eql(u8, parsed.method, "POST"))
            .POST
        else if (std.mem.eql(u8, parsed.method, "PUT"))
            .PUT
        else if (std.mem.eql(u8, parsed.method, "DELETE"))
            .DELETE
        else if (std.mem.eql(u8, parsed.method, "PATCH"))
            .PATCH
        else
            .POST;

        // Use fetch for the request
        const result = client.fetch(.{
            .location = .{ .url = self.config.forward_url },
            .method = method,
            .payload = if (parsed.body.len > 0) parsed.body else null,
            .extra_headers = extra_headers_buf[0..extra_count],
        }) catch return error.ConnectionFailed;

        const status_code: u16 = @intFromEnum(result.status);

        return ForwardResult{
            .status_code = status_code,
            .body = "",
        };
    }

    pub fn exportAllChains(self: *Proxy) !void {
        if (self.config.export_path) |path| {
            var chains: std.ArrayList(Chain) = .empty;
            defer chains.deinit(self.allocator);

            var iter = self.engine.chains.valueIterator();
            while (iter.next()) |c| {
                try chains.append(self.allocator, c.*);
            }

            try export_mod.exportTraces(self.allocator, chains.items, path);

            std.debug.print("\n  \x1b[32m✓ Traces exported to {s}\x1b[0m\n", .{path});
        }
    }

    pub fn deinit(self: *Proxy) void {
        self.engine.deinit();
    }
};

// ── Raw HTTP parsing helpers ──────────────────────────────────────

const ParsedRequest = struct {
    method: []const u8,
    path: []const u8,
    headers: []const Hop.Header,
    body: []const u8,
};

fn parseRawRequest(data: []const u8) !ParsedRequest {
    const line_end = std.mem.indexOf(u8, data, "\r\n") orelse return error.MalformedRequest;
    const request_line = data[0..line_end];

    var parts = std.mem.splitScalar(u8, request_line, ' ');
    const method = parts.next() orelse return error.MalformedRequest;
    const path = parts.next() orelse return error.MalformedRequest;

    const S = struct {
        var header_storage: [32]Hop.Header = undefined;
    };
    var header_count: usize = 0;

    var rest = data[line_end + 2 ..];
    while (rest.len > 0) {
        if (std.mem.startsWith(u8, rest, "\r\n")) {
            rest = rest[2..];
            break;
        }

        const h_end = std.mem.indexOf(u8, rest, "\r\n") orelse break;
        const header_line = rest[0..h_end];

        if (std.mem.indexOf(u8, header_line, ": ")) |colon| {
            if (header_count < S.header_storage.len) {
                S.header_storage[header_count] = .{
                    .name = header_line[0..colon],
                    .value = header_line[colon + 2 ..],
                };
                header_count += 1;
            }
        }

        rest = rest[h_end + 2 ..];
    }

    return ParsedRequest{
        .method = method,
        .path = path,
        .headers = S.header_storage[0..header_count],
        .body = rest,
    };
}

fn sendErrorResponse(stream: std.net.Stream, status: u16, message: []const u8) !void {
    var buf: [1024]u8 = undefined;
    const response = std.fmt.bufPrint(&buf, "HTTP/1.1 {d} {s}\r\nContent-Type: text/plain\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n{s}", .{
        status,
        message,
        message.len,
        message,
    }) catch return;
    stream.writeAll(response) catch {};
}

fn sendRawResponse(stream: std.net.Stream, status: u16, body: []const u8) !void {
    var hdr_buf: [512]u8 = undefined;
    const status_text = switch (status) {
        200 => "OK",
        201 => "Created",
        204 => "No Content",
        301 => "Moved Permanently",
        302 => "Found",
        400 => "Bad Request",
        401 => "Unauthorized",
        403 => "Forbidden",
        404 => "Not Found",
        500 => "Internal Server Error",
        502 => "Bad Gateway",
        503 => "Service Unavailable",
        else => "Unknown",
    };

    const header = std.fmt.bufPrint(&hdr_buf, "HTTP/1.1 {d} {s}\r\nContent-Type: application/json\r\nContent-Length: {d}\r\nConnection: close\r\n\r\n", .{
        status,
        status_text,
        body.len,
    }) catch return;

    stream.writeAll(header) catch {};
    if (body.len > 0) {
        stream.writeAll(body) catch {};
    }
}
