const std = @import("std");

/// Represents a single hop in a webhook chain
pub const Hop = struct {
    id: u64,
    timestamp_ns: i128,
    method: []const u8,
    path: []const u8,
    status_code: u16,
    latency_us: i64, // microseconds
    request_body: []const u8,
    response_body: []const u8,
    request_headers: []const Header,
    response_headers: []const Header,
    correlation_id: ?[]const u8,
    direction: Direction,
    error_msg: ?[]const u8,

    pub const Direction = enum {
        incoming,
        outgoing,
    };

    pub const Header = struct {
        name: []const u8,
        value: []const u8,
    };

    pub fn statusClass(self: *const Hop) StatusClass {
        return switch (self.status_code) {
            200...299 => .success,
            300...399 => .redirect,
            400...499 => .client_error,
            500...599 => .server_error,
            else => .unknown,
        };
    }
};

pub const StatusClass = enum {
    success,
    redirect,
    client_error,
    server_error,
    unknown,
};

/// A chain is a correlated sequence of hops (unmanaged ArrayList)
pub const Chain = struct {
    correlation_id: []const u8,
    hops: std.ArrayList(Hop),
    start_time_ns: i128,
    is_complete: bool,

    pub fn init(correlation_id: []const u8) Chain {
        return .{
            .correlation_id = correlation_id,
            .hops = .empty,
            .start_time_ns = std.time.nanoTimestamp(),
            .is_complete = false,
        };
    }

    pub fn addHop(self: *Chain, allocator: std.mem.Allocator, hop: Hop) !void {
        try self.hops.append(allocator, hop);
    }

    pub fn totalLatencyUs(self: *const Chain) i64 {
        var total: i64 = 0;
        for (self.hops.items) |hop| {
            total += hop.latency_us;
        }
        return total;
    }

    pub fn hasErrors(self: *const Chain) bool {
        for (self.hops.items) |hop| {
            if (hop.status_code >= 400 or hop.error_msg != null) return true;
        }
        return false;
    }

    pub fn deinit(self: *Chain, allocator: std.mem.Allocator) void {
        self.hops.deinit(allocator);
    }
};

/// The correlation engine tracks and groups requests into chains
pub const CorrelationEngine = struct {
    allocator: std.mem.Allocator,
    chains: std.StringHashMap(Chain),
    correlate_header: []const u8,
    next_hop_id: u64,

    pub fn init(allocator: std.mem.Allocator, correlate_header: []const u8) CorrelationEngine {
        return .{
            .allocator = allocator,
            .chains = std.StringHashMap(Chain).init(allocator),
            .correlate_header = correlate_header,
            .next_hop_id = 0,
        };
    }

    pub fn nextHopId(self: *CorrelationEngine) u64 {
        const id = self.next_hop_id;
        self.next_hop_id += 1;
        return id;
    }

    /// Find or create a chain for the given correlation ID
    pub fn getOrCreateChain(self: *CorrelationEngine, correlation_id: []const u8) !*Chain {
        const result = try self.chains.getOrPut(correlation_id);
        if (!result.found_existing) {
            result.value_ptr.* = Chain.init(correlation_id);
        }
        return result.value_ptr;
    }

    /// Extract correlation ID from headers, or generate one based on timestamp
    pub fn extractCorrelationId(self: *CorrelationEngine, headers: []const Hop.Header) []const u8 {
        for (headers) |h| {
            if (std.ascii.eqlIgnoreCase(h.name, self.correlate_header)) {
                return h.value;
            }
        }
        return "auto-chain";
    }

    pub fn deinit(self: *CorrelationEngine) void {
        var iter = self.chains.valueIterator();
        while (iter.next()) |chain| {
            chain.deinit(self.allocator);
        }
        self.chains.deinit();
    }
};
