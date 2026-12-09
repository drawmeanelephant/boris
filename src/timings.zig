//! Opt-in phase timing and counter instrumentation (`--timings`).
//!
//! The default product path never constructs a `Recorder`, so default
//! stdout/stderr behavior, diagnostics, exit codes, published artifacts, and
//! `--quiet` semantics are untouched when `--timings` is not requested.
//!
//! When a `Recorder` is present it only observes: it cannot influence
//! compilation, publication, or failure behavior, and it is never a source of
//! truth for correctness. Durations come from the monotonic `awake` clock
//! (nanoseconds, integer), so the JSON report is deterministic in shape and
//! key order even though wall times obviously vary between runs.
//!
//! Phase semantics:
//! - `scan` / `parse` / `graph_validate` / `dependency_resolve` are the shared
//!   compiler-core phases (IR, RAG, context, llms, RSS, validate, and the HTML
//!   path's load/freeze/dependency work).
//! - `fingerprint` / `dependency_expand` / `render` / `heading_harvest` through
//!   `proof_pack` are the HTML publication pipeline phases. Non-HTML modes
//!   never record them; `dependency_expand` runs in every incremental HTML
//!   build to attribute reverse-dependency expansion.
//!
//! Counter semantics:
//! - `page_reads`: number of page source file reads (load, dependency/shared
//!   fallback, standalone render fallback).
//! - `include_reads`: number of transitive include file reads; memoization
//!   (#760) counts each unique fragment once per build, not per consumer page.
//! - `hash_bytes`: payload bytes fed into page fingerprints.
//! - `link_resolutions`: local references resolved by the output link audit.
//! - `fast_path_hits`: heading-harvest cache-key hits, pre-expansion
//!   fingerprint freshness hits, and common route resolutions completed in
//!   caller-owned scratch. Do not treat this aggregate counter as a dirty-page
//!   or final cached-page count; use `dirty_pages` and `cached_page_skips`.
//! - `dirty_pages`: HTML publication pages marked dirty and sent to render
//!   after fingerprinting and any incremental reverse-dependency expansion
//!   (`0` in validation-only and non-HTML runs).
//! - `cached_page_skips`: HTML publication pages whose HTML render was skipped
//!   because their cached output remained fresh after fingerprinting and
//!   expansion (`0` in validation-only and non-HTML runs).
//! - `output_reads`: completed reads of generated, staged, or committed
//!   target-tree output and cache/ownership files during HTML publication and
//!   verification (ownership markers, incremental cache metadata, freshness
//!   checks, cache manifest hashing, search indexing, link audit, artifact
//!   inventory, committed-inventory prior-ownership lookups, evidence-reuse
//!   state load/verification, publication checks/claims/touches/proof-pack
//!   inputs and staged pair read-backs, and evidence-state recording).
//! - `output_hashes`: SHA-256 hashes computed over generated, staged, or
//!   committed output files across those passes (including checks, claims,
//!   touches, proof-pack inputs, generated Proof Pack JSON digest, and
//!   evidence-reuse state verification/recording).
//! - `committed_files`: staged files committed into the target directory by
//!   the staged payload transaction (including the deferred artifact inventory).
//! - `staged_page_writes`: dirty HTML pages written into the target staging
//!   directory during `render`.
//! - `unchanged_page_reuses`: dirty HTML pages whose assembled bytes matched
//!   the already-verified live target output (exact length and SHA-256) and
//!   therefore skipped staging and commit.
//! - `stage_renames`: filesystem rename operations executed to stage and
//!   commit the target payload transaction (intra-stage atomic replaces plus
//!   commit-time file or whole-tree directory renames into the live target).

const std = @import("std");
const Io = std.Io;
const json_out = @import("json_out.zig");

pub const Phase = enum {
    scan,
    parse,
    graph_validate,
    dependency_resolve,
    fingerprint,
    dependency_expand,
    render,
    heading_harvest,
    search,
    link_audit,
    inventory,
    stage_commit,
    checks,
    claims,
    touches,
    proof_pack,
};

pub const Counter = enum {
    page_reads,
    include_reads,
    hash_bytes,
    link_resolutions,
    fast_path_hits,
    dirty_pages,
    cached_page_skips,
    output_reads,
    output_hashes,
    committed_files,
    staged_page_writes,
    unchanged_page_reuses,
    stage_renames,
};

const PhaseCount = @typeInfo(Phase).@"enum".field_names.len;
const CounterCount = @typeInfo(Counter).@"enum".field_names.len;

pub const Recorder = struct {
    /// I/O handle used to read the monotonic clock. Plain value copy; the
    /// recorder never performs file or stream I/O.
    io: Io,
    /// Accumulated nanoseconds per phase.
    phase_ns: [PhaseCount]u64 = @splat(0),
    /// Monotonic start timestamp per phase (null when not currently running).
    active: [PhaseCount]?Io.Timestamp = @splat(null),
    /// True once a phase has been started; only these appear in the report.
    ever_started: [PhaseCount]bool = @splat(false),
    counters: [CounterCount]u64 = @splat(0),
    /// Monotonic start of the recorded run (report `totalNs` baseline).
    run_start: Io.Timestamp = Io.Timestamp.zero,

    pub fn init(io: Io) Recorder {
        var recorder: Recorder = .{ .io = io };
        recorder.run_start = Io.Timestamp.now(io, .awake);
        return recorder;
    }

    pub fn start(self: *Recorder, phase: Phase) void {
        const idx = @backingInt(phase);
        if (self.active[idx] == null) {
            self.active[idx] = Io.Timestamp.now(self.io, .awake);
            self.ever_started[idx] = true;
        }
    }

    pub fn stop(self: *Recorder, phase: Phase) void {
        const idx = @backingInt(phase);
        const started = self.active[idx] orelse return;
        const elapsed = Io.Timestamp.durationTo(started, Io.Timestamp.now(self.io, .awake));
        if (elapsed.nanoseconds > 0) {
            self.phase_ns[idx] += @intCast(elapsed.nanoseconds);
        }
        self.active[idx] = null;
    }

    /// Stop every still-active phase so an error path that returns mid-phase
    /// still contributes its elapsed tail to the report.
    pub fn stopAll(self: *Recorder) void {
        inline for (@typeInfo(Phase).@"enum".field_names, 0..) |_, i| self.stop(@fromBackingInt(@intCast(i)));
    }

    pub fn bump(self: *Recorder, counter: Counter, amount: u64) void {
        self.counters[@backingInt(counter)] += amount;
    }

    /// Direct pointer to a counter, for callees that increment without holding
    /// a `Recorder` (e.g. the link audit's per-reference hot path).
    pub fn counterPtr(self: *Recorder, counter: Counter) *u64 {
        return &self.counters[@backingInt(counter)];
    }

    pub fn totalNs(self: *const Recorder) u64 {
        const elapsed = Io.Timestamp.durationTo(self.run_start, Io.Timestamp.now(self.io, .awake));
        if (elapsed.nanoseconds <= 0) return 0;
        return @intCast(elapsed.nanoseconds);
    }

    /// Deterministic pretty JSON report. Phases appear in canonical enum order
    /// and only when they were started at least once; counters always appear.
    /// Durations and totals are integer nanoseconds.
    pub fn renderJson(self: *const Recorder, gpa: std.mem.Allocator, mode: []const u8) ![]u8 {
        var buf: std.ArrayList(u8) = .empty;
        errdefer buf.deinit(gpa);

        try buf.appendSlice(gpa, "{\n");
        try writeStringField(&buf, gpa, "format", "boris-timings");
        try writeStringField(&buf, gpa, "schemaVersion", "1");
        try writeStringField(&buf, gpa, "mode", mode);

        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "\"phases\": {\n");
        var first_phase = true;
        inline for (@typeInfo(Phase).@"enum".field_names, 0..) |field, i| {
            if (self.ever_started[i]) {
                if (!first_phase) try buf.appendSlice(gpa, ",\n");
                first_phase = false;
                try json_out.indent(&buf, gpa, 2);
                try json_out.writeString(&buf, gpa, field);
                try buf.appendSlice(gpa, ": ");
                try appendU64(&buf, gpa, self.phase_ns[i]);
            }
        }
        try buf.appendSlice(gpa, "\n");
        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "},\n");

        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "\"counters\": {\n");
        var first_counter = true;
        inline for (@typeInfo(Counter).@"enum".field_names, 0..) |field, i| {
            if (!first_counter) try buf.appendSlice(gpa, ",\n");
            first_counter = false;
            try json_out.indent(&buf, gpa, 2);
            try json_out.writeString(&buf, gpa, field);
            try buf.appendSlice(gpa, ": ");
            try appendU64(&buf, gpa, self.counters[i]);
        }
        try buf.appendSlice(gpa, "\n");
        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "},\n");

        try json_out.indent(&buf, gpa, 1);
        try buf.appendSlice(gpa, "\"totalNs\": ");
        try appendU64(&buf, gpa, self.totalNs());
        try buf.appendSlice(gpa, "\n}\n");
        return buf.toOwnedSlice(gpa);
    }
};

fn writeStringField(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, name: []const u8, value: []const u8) !void {
    try json_out.indent(buf, gpa, 1);
    try json_out.writeString(buf, gpa, name);
    try buf.appendSlice(gpa, ": ");
    try json_out.writeString(buf, gpa, value);
    try buf.appendSlice(gpa, ",\n");
}

fn appendU64(buf: *std.ArrayList(u8), gpa: std.mem.Allocator, v: u64) !void {
    var tmp: [32]u8 = undefined;
    const piece = try std.fmt.bufPrint(&tmp, "{d}", .{v});
    try buf.appendSlice(gpa, piece);
}

// --- tests ------------------------------------------------------------------

/// Real sleep so two back-to-back monotonic clock reads (macOS ticks are
/// ~41ns) cannot land on the same tick and legitimately record 0 elapsed.
fn sleepOneMs() !void {
    const d = std.Io.Clock.Duration{
        .raw = std.Io.Duration.fromMilliseconds(1),
        .clock = .real,
    };
    _ = try d.sleep(std.testing.io);
}

test "recorder accumulates elapsed time and counters" {
    var recorder = Recorder.init(std.testing.io);
    recorder.start(.scan);
    try sleepOneMs();
    recorder.stop(.scan);
    recorder.bump(.page_reads, 3);
    recorder.bump(.page_reads, 2);
    try std.testing.expect(recorder.phase_ns[@backingInt(Phase.scan)] > 0);
    try std.testing.expectEqual(@as(u64, 5), recorder.counters[@backingInt(Counter.page_reads)]);
    try std.testing.expect(recorder.totalNs() > 0);
}

test "double start is idempotent and stop without start is a no-op" {
    var recorder = Recorder.init(std.testing.io);
    recorder.stop(.parse); // no-op
    recorder.start(.parse);
    recorder.start(.parse);
    try sleepOneMs();
    recorder.stop(.parse);
    recorder.stop(.parse); // no-op
    try std.testing.expect(recorder.phase_ns[@backingInt(Phase.parse)] > 0);
}

test "counterPtr points into the recorder" {
    var recorder = Recorder.init(std.testing.io);
    recorder.counterPtr(.link_resolutions).* += 7;
    try std.testing.expectEqual(@as(u64, 7), recorder.counters[@backingInt(Counter.link_resolutions)]);
}

test "stopAll closes phases left active by an error path" {
    var recorder = Recorder.init(std.testing.io);
    recorder.start(.render);
    try sleepOneMs();
    recorder.stopAll();
    try std.testing.expect(recorder.phase_ns[@backingInt(Phase.render)] > 0);
    try std.testing.expect(recorder.active[@backingInt(Phase.render)] == null);
}

test "renderJson reports only started phases in canonical order" {
    const gpa = std.testing.allocator;
    var recorder = Recorder.init(std.testing.io);
    recorder.start(.scan);
    recorder.stop(.scan);
    recorder.start(.parse);
    recorder.stop(.parse);
    recorder.bump(.fast_path_hits, 1);

    const bytes = try recorder.renderJson(gpa, "ir");
    defer gpa.free(bytes);
    try std.testing.expectEqualStrings("boris-timings", try jsonFieldString(bytes, "format"));
    try std.testing.expectEqualStrings("1", try jsonFieldString(bytes, "schemaVersion"));
    try std.testing.expectEqualStrings("ir", try jsonFieldString(bytes, "mode"));
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"scan\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"dependency_expand\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"render\"") == null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"page_reads\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"fast_path_hits\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"dirty_pages\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"cached_page_skips\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"output_reads\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"output_hashes\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"committed_files\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"staged_page_writes\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"unchanged_page_reuses\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bytes, "\"stage_renames\"") != null);

    // Canonical phase order: scan precedes parse.
    const scan_pos = std.mem.indexOf(u8, bytes, "\"scan\"").?;
    const parse_pos = std.mem.indexOf(u8, bytes, "\"parse\"").?;
    try std.testing.expect(scan_pos < parse_pos);

    // Canonical counter order: additive counters follow fast_path_hits.
    const fast_pos = std.mem.indexOf(u8, bytes, "\"fast_path_hits\"").?;
    const dirty_pos = std.mem.indexOf(u8, bytes, "\"dirty_pages\"").?;
    const cached_pos = std.mem.indexOf(u8, bytes, "\"cached_page_skips\"").?;
    const reads_pos = std.mem.indexOf(u8, bytes, "\"output_reads\"").?;
    const hashes_pos = std.mem.indexOf(u8, bytes, "\"output_hashes\"").?;
    const committed_pos = std.mem.indexOf(u8, bytes, "\"committed_files\"").?;
    const staged_writes_pos = std.mem.indexOf(u8, bytes, "\"staged_page_writes\"").?;
    const unchanged_reuses_pos = std.mem.indexOf(u8, bytes, "\"unchanged_page_reuses\"").?;
    const stage_renames_pos = std.mem.indexOf(u8, bytes, "\"stage_renames\"").?;
    try std.testing.expect(fast_pos < dirty_pos);
    try std.testing.expect(dirty_pos < cached_pos);
    try std.testing.expect(cached_pos < reads_pos);
    try std.testing.expect(reads_pos < hashes_pos);
    try std.testing.expect(hashes_pos < committed_pos);
    try std.testing.expect(committed_pos < staged_writes_pos);
    try std.testing.expect(staged_writes_pos < unchanged_reuses_pos);
    try std.testing.expect(unchanged_reuses_pos < stage_renames_pos);
}

test "renderJson places dependency_expand between fingerprint and render and stage_commit between inventory and checks" {
    const gpa = std.testing.allocator;
    var recorder = Recorder.init(std.testing.io);
    recorder.start(.fingerprint);
    recorder.stop(.fingerprint);
    recorder.start(.dependency_expand);
    recorder.stop(.dependency_expand);
    recorder.start(.render);
    recorder.stop(.render);
    recorder.start(.inventory);
    recorder.stop(.inventory);
    recorder.start(.stage_commit);
    recorder.stop(.stage_commit);
    recorder.start(.checks);
    recorder.stop(.checks);

    const bytes = try recorder.renderJson(gpa, "html");
    defer gpa.free(bytes);
    const fp_pos = std.mem.indexOf(u8, bytes, "\"fingerprint\"").?;
    const expand_pos = std.mem.indexOf(u8, bytes, "\"dependency_expand\"").?;
    const render_pos = std.mem.indexOf(u8, bytes, "\"render\"").?;
    const inv_pos = std.mem.indexOf(u8, bytes, "\"inventory\"").?;
    const commit_pos = std.mem.indexOf(u8, bytes, "\"stage_commit\"").?;
    const checks_pos = std.mem.indexOf(u8, bytes, "\"checks\"").?;
    try std.testing.expect(fp_pos < expand_pos);
    try std.testing.expect(expand_pos < render_pos);
    try std.testing.expect(render_pos < inv_pos);
    try std.testing.expect(inv_pos < commit_pos);
    try std.testing.expect(commit_pos < checks_pos);
}

fn jsonFieldString(json: []const u8, field: []const u8) ![]const u8 {
    var key_buf: [128]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "\"{s}\": \"", .{field});
    const start = std.mem.indexOf(u8, json, key) orelse return error.MissingField;
    const rest = json[start + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return error.MissingQuote;
    return rest[0..end];
}
