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
//! - `evidence_state` measures publication evidence-reuse state validation
//!   (before evidence derivation, unless `--refresh-evidence` is set) and
//!   post-derivation state recording (on incremental builds), not evidence
//!   derivation itself. It may aggregate disjoint pre-derivation and
//!   post-derivation spans. When reuse succeeds, `checks`, `claims`,
//!   `touches`, and `proof_pack` do not run and are omitted from `phases`.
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
    evidence_state,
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

comptime {
    std.debug.assert(PhaseCount <= 32);
}

pub const Overlap = struct {
    outer: Phase,
    inner: Phase,
};

pub const Clock = struct {
    ctx: *anyopaque,
    now_fn: *const fn (ctx: *anyopaque) Io.Timestamp,

    pub fn now(self: Clock) Io.Timestamp {
        return self.now_fn(self.ctx);
    }
};

pub const FakeClock = struct {
    now_ns: i96 = 0,

    pub fn advance(self: *FakeClock, delta_ns: u64) void {
        self.now_ns += delta_ns;
    }

    pub fn timestamp(self: *const FakeClock) Io.Timestamp {
        return .{ .nanoseconds = self.now_ns };
    }

    pub fn clock(self: *FakeClock) Clock {
        return .{ .ctx = self, .now_fn = readNow };
    }

    fn readNow(ctx: *anyopaque) Io.Timestamp {
        const self: *const FakeClock = @ptrCast(@alignCast(ctx));
        return self.timestamp();
    }
};

pub const Recorder = struct {
    /// I/O handle used to read the monotonic clock. Plain value copy; the
    /// recorder never performs file or stream I/O.
    io: Io,
    /// Optional monotonic clock override for deterministic tests. Production
    /// callers leave this null and read `Io.Timestamp.now(io, .awake)`.
    clock_override: ?Clock = null,
    /// Accumulated nanoseconds per phase.
    phase_ns: [PhaseCount]u64 = @splat(0),
    /// Monotonic start timestamp per phase (null when not currently running).
    active: [PhaseCount]?Io.Timestamp = @splat(null),
    /// Bitset mirroring non-null entries in `active` for O(1) overlap checks.
    active_mask: u32 = 0,
    /// True once a phase has been started; only these appear in the report.
    ever_started: [PhaseCount]bool = @splat(false),
    /// Number of times `start` activated a phase while another distinct phase
    /// was still active. Internal observation only (not emitted in JSON).
    overlap_count: u64 = 0,
    /// First observed concurrent-phase pair, if `overlap_count > 0`.
    first_overlap: ?Overlap = null,
    counters: [CounterCount]u64 = @splat(0),
    /// Monotonic start of the recorded run (report `totalNs` baseline).
    run_start: Io.Timestamp = Io.Timestamp.zero,

    fn now(self: *const Recorder) Io.Timestamp {
        if (self.clock_override) |clk| return clk.now();
        return Io.Timestamp.now(self.io, .awake);
    }

    pub fn init(io: Io) Recorder {
        var recorder: Recorder = .{ .io = io };
        recorder.run_start = recorder.now();
        return recorder;
    }

    pub fn initWithClock(io: Io, clock: Clock) Recorder {
        var recorder: Recorder = .{ .io = io, .clock_override = clock };
        recorder.run_start = recorder.now();
        return recorder;
    }

    pub fn start(self: *Recorder, phase: Phase) void {
        const idx = @backingInt(phase);
        if (self.active[idx] == null) {
            if (self.active_mask != 0) {
                self.overlap_count += 1;
                if (self.first_overlap == null) {
                    self.first_overlap = .{
                        .outer = @fromBackingInt(@intCast(@ctz(self.active_mask))),
                        .inner = phase,
                    };
                }
            }
            self.active[idx] = self.now();
            self.active_mask |= @as(u32, 1) << @intCast(idx);
            self.ever_started[idx] = true;
        }
    }

    pub fn stop(self: *Recorder, phase: Phase) void {
        const idx = @backingInt(phase);
        const started = self.active[idx] orelse return;
        const elapsed = Io.Timestamp.durationTo(started, self.now());
        if (elapsed.nanoseconds > 0) {
            self.phase_ns[idx] += @intCast(elapsed.nanoseconds);
        }
        self.active[idx] = null;
        self.active_mask &= ~(@as(u32, 1) << @intCast(idx));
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

    pub fn phaseNs(self: *const Recorder, phase: Phase) u64 {
        return self.phase_ns[@backingInt(phase)];
    }

    pub fn sumPhaseNs(self: *const Recorder) u64 {
        var total: u64 = 0;
        for (self.phase_ns) |ns| total += ns;
        return total;
    }

    pub fn activePhaseCount(self: *const Recorder) usize {
        return @popCount(self.active_mask);
    }

    pub fn hasOverlap(self: *const Recorder) bool {
        return self.overlap_count > 0;
    }

    pub fn startedPhaseCount(self: *const Recorder) usize {
        var count: usize = 0;
        for (self.ever_started) |started| {
            if (started) count += 1;
        }
        return count;
    }

    pub fn totalNs(self: *const Recorder) u64 {
        const elapsed = Io.Timestamp.durationTo(self.run_start, self.now());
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

test "recorder accumulates elapsed time and counters" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
    recorder.start(.scan);
    clk.advance(1_250);
    recorder.stop(.scan);
    recorder.bump(.page_reads, 3);
    recorder.bump(.page_reads, 2);
    try std.testing.expectEqual(@as(u64, 1_250), recorder.phaseNs(.scan));
    try std.testing.expectEqual(@as(u64, 5), recorder.counters[@backingInt(Counter.page_reads)]);
    try std.testing.expectEqual(@as(u64, 1_250), recorder.totalNs());
    try std.testing.expect(!recorder.hasOverlap());
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
}

test "double start is idempotent and stop without start is a no-op" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
    recorder.stop(.parse); // no-op
    recorder.start(.parse);
    clk.advance(400);
    recorder.start(.parse); // idempotent on the same phase; not a cross-phase overlap
    clk.advance(600);
    recorder.stop(.parse);
    recorder.stop(.parse); // no-op
    try std.testing.expectEqual(@as(u64, 1_000), recorder.phaseNs(.parse));
    try std.testing.expect(!recorder.hasOverlap());
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
}

test "counterPtr points into the recorder" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
    recorder.counterPtr(.link_resolutions).* += 7;
    try std.testing.expectEqual(@as(u64, 7), recorder.counters[@backingInt(Counter.link_resolutions)]);
}

test "stopAll closes phases left active by an error path" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
    recorder.start(.render);
    try std.testing.expectEqual(@as(usize, 1), recorder.activePhaseCount());
    clk.advance(2_500);
    recorder.stopAll();
    try std.testing.expectEqual(@as(u64, 2_500), recorder.phaseNs(.render));
    try std.testing.expect(recorder.active[@backingInt(Phase.render)] == null);
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
    try std.testing.expect(!recorder.hasOverlap());
    try std.testing.expect(recorder.sumPhaseNs() <= recorder.totalNs());
}

test "real monotonic clock satisfies disjoint phase sum bound without sleeps" {
    var recorder = Recorder.init(std.testing.io);
    recorder.start(.scan);
    recorder.stop(.scan);
    recorder.start(.parse);
    recorder.stop(.parse);
    const total = recorder.totalNs();
    try std.testing.expect(recorder.ever_started[@backingInt(Phase.scan)]);
    try std.testing.expect(recorder.ever_started[@backingInt(Phase.parse)]);
    try std.testing.expect(!recorder.hasOverlap());
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
    try std.testing.expect(recorder.sumPhaseNs() <= total);
}

test "disjoint phases remain load-invariant under simulated scheduler contention" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());

    const steps = [_]struct { phase: Phase, work_ns: u64, gap_ns: u64 }{
        .{ .phase = .scan, .work_ns = 200, .gap_ns = 15_000_000 },
        .{ .phase = .parse, .work_ns = 50_000_000, .gap_ns = 100 },
        .{ .phase = .graph_validate, .work_ns = 100_000_000, .gap_ns = 500 },
        .{ .phase = .dependency_resolve, .work_ns = 250, .gap_ns = 100 },
        .{ .phase = .fingerprint, .work_ns = 400, .gap_ns = 50 },
        .{ .phase = .dependency_expand, .work_ns = 75_000_000, .gap_ns = 50 },
        .{ .phase = .heading_harvest, .work_ns = 300, .gap_ns = 50 },
        .{ .phase = .fingerprint, .work_ns = 150, .gap_ns = 50 },
        .{ .phase = .render, .work_ns = 1_000, .gap_ns = 20_000_000 },
        .{ .phase = .search, .work_ns = 500, .gap_ns = 50 },
        .{ .phase = .link_audit, .work_ns = 600, .gap_ns = 50 },
        .{ .phase = .inventory, .work_ns = 400, .gap_ns = 50 },
        .{ .phase = .stage_commit, .work_ns = 250, .gap_ns = 50 },
        .{ .phase = .evidence_state, .work_ns = 180, .gap_ns = 50 },
        .{ .phase = .checks, .work_ns = 300, .gap_ns = 50 },
        .{ .phase = .claims, .work_ns = 250, .gap_ns = 50 },
        .{ .phase = .touches, .work_ns = 200, .gap_ns = 50 },
        .{ .phase = .proof_pack, .work_ns = 350, .gap_ns = 50 },
        .{ .phase = .evidence_state, .work_ns = 120, .gap_ns = 0 },
    };
    for (steps) |step| {
        recorder.start(step.phase);
        clk.advance(step.work_ns);
        recorder.stop(step.phase);
        clk.advance(step.gap_ns);
    }

    const total = recorder.totalNs();
    try std.testing.expectEqual(@as(usize, PhaseCount), recorder.startedPhaseCount());
    try std.testing.expect(!recorder.hasOverlap());
    try std.testing.expect(recorder.first_overlap == null);
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
    try std.testing.expect(recorder.sumPhaseNs() <= total);
    try std.testing.expectEqual(@as(u64, 550), recorder.phaseNs(.fingerprint));
    try std.testing.expectEqual(@as(u64, 75_000_000), recorder.phaseNs(.dependency_expand));
    try std.testing.expectEqual(@as(u64, 300), recorder.phaseNs(.evidence_state));
}

fn simulateFunctionScopedGraphValidateBug(recorder: *Recorder, clk: *FakeClock) void {
    // Deliberate regression shape: function-scoped defer leaves graph_validate
    // active across all subsequent phases in the same function.
    recorder.start(.graph_validate);
    defer recorder.stop(.graph_validate);
    clk.advance(100);

    recorder.start(.dependency_resolve);
    clk.advance(200);
    recorder.stop(.dependency_resolve);

    recorder.start(.fingerprint);
    clk.advance(300);
    recorder.stop(.fingerprint);

    recorder.start(.dependency_expand);
    clk.advance(150);
    recorder.stop(.dependency_expand);

    recorder.start(.render);
    clk.advance(1_000);
    recorder.stop(.render);
}

test "function-scoped overlapping defer timer fails loudly on overlap and sum bound" {
    var clk: FakeClock = .{};
    var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
    simulateFunctionScopedGraphValidateBug(&recorder, &clk);
    const total = recorder.totalNs();

    try std.testing.expect(recorder.hasOverlap());
    try std.testing.expectEqual(@as(u64, 4), recorder.overlap_count);
    try std.testing.expectEqual(
        Overlap{ .outer = .graph_validate, .inner = .dependency_resolve },
        recorder.first_overlap.?,
    );
    try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
    try std.testing.expectEqual(@as(u64, 1_750), total);
    try std.testing.expectEqual(@as(u64, 3_400), recorder.sumPhaseNs());
    try std.testing.expect(recorder.sumPhaseNs() > total);
}

fn simulateFingerprintLeakAcrossDependencyExpand(recorder: *Recorder, clk: *FakeClock) void {
    recorder.start(.fingerprint);
    defer recorder.stop(.fingerprint);
    clk.advance(250);

    recorder.start(.dependency_expand);
    clk.advance(120);
    recorder.stop(.dependency_expand);
}

fn simulateDependencyExpandLeakAcrossRender(recorder: *Recorder, clk: *FakeClock) void {
    recorder.start(.fingerprint);
    clk.advance(250);
    recorder.stop(.fingerprint);

    recorder.start(.dependency_expand);
    defer recorder.stop(.dependency_expand);
    clk.advance(120);

    recorder.start(.render);
    clk.advance(900);
    recorder.stop(.render);
}

test "overlapping dependency_expand timer fails loudly without hiding attribution" {
    {
        var clk: FakeClock = .{};
        var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
        simulateFingerprintLeakAcrossDependencyExpand(&recorder, &clk);
        const total = recorder.totalNs();
        try std.testing.expect(recorder.hasOverlap());
        try std.testing.expectEqual(
            Overlap{ .outer = .fingerprint, .inner = .dependency_expand },
            recorder.first_overlap.?,
        );
        try std.testing.expect(recorder.sumPhaseNs() > total);
        try std.testing.expectEqual(@as(u64, 120), recorder.phaseNs(.dependency_expand));
    }
    {
        var clk: FakeClock = .{};
        var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
        simulateDependencyExpandLeakAcrossRender(&recorder, &clk);
        const total = recorder.totalNs();
        try std.testing.expect(recorder.hasOverlap());
        try std.testing.expectEqual(
            Overlap{ .outer = .dependency_expand, .inner = .render },
            recorder.first_overlap.?,
        );
        try std.testing.expect(recorder.sumPhaseNs() > total);
        try std.testing.expectEqual(@as(u64, 1_020), recorder.phaseNs(.dependency_expand));
    }
}

test "repeated-run minima separate scheduler spikes from deterministic overlap" {
    const spike_ns: u64 = 10_000_000;
    const runs = 5;

    // Contended disjoint runs: individual runs hit large scheduler spikes on
    // tiny phases (flipping single-run pairwise checks), while per-phase minima
    // recover the uncontended hierarchy and every run stays load-invariant.
    var min_g: u64 = std.math.maxInt(u64);
    var min_d: u64 = std.math.maxInt(u64);
    var min_expand: u64 = std.math.maxInt(u64);
    var min_render_side: u64 = std.math.maxInt(u64);
    var min_post_expand: u64 = std.math.maxInt(u64);
    var saw_single_run_flip = false;

    for (0..runs) |run_idx| {
        var clk: FakeClock = .{};
        var recorder = Recorder.initWithClock(std.testing.io, clk.clock());

        recorder.start(.graph_validate);
        clk.advance(50 + if (run_idx == 0) spike_ns else 0);
        recorder.stop(.graph_validate);

        recorder.start(.dependency_resolve);
        clk.advance(80 + if (run_idx == 2) spike_ns else 0);
        recorder.stop(.dependency_resolve);

        recorder.start(.fingerprint);
        clk.advance(400);
        recorder.stop(.fingerprint);

        recorder.start(.dependency_expand);
        clk.advance(60 + if (run_idx == 3) spike_ns else 0);
        recorder.stop(.dependency_expand);

        recorder.start(.render);
        clk.advance(2_000 + if (run_idx == 1) spike_ns else 0);
        recorder.stop(.render);

        const total = recorder.totalNs();
        try std.testing.expect(!recorder.hasOverlap());
        try std.testing.expectEqual(@as(usize, 0), recorder.activePhaseCount());
        try std.testing.expect(recorder.sumPhaseNs() <= total);

        const g = recorder.phaseNs(.graph_validate);
        const d = recorder.phaseNs(.dependency_resolve);
        const expand = recorder.phaseNs(.dependency_expand);
        const post_expand = recorder.phaseNs(.render);
        const render_side = recorder.phaseNs(.fingerprint) + expand + post_expand;

        if (g >= render_side) saw_single_run_flip = true;

        min_g = @min(min_g, g);
        min_d = @min(min_d, d);
        min_expand = @min(min_expand, expand);
        min_render_side = @min(min_render_side, render_side);
        min_post_expand = @min(min_post_expand, post_expand);
    }

    try std.testing.expect(saw_single_run_flip);
    try std.testing.expect(min_g < min_render_side);
    try std.testing.expect(min_d < min_render_side);
    try std.testing.expect(min_expand < min_post_expand);

    // Deterministic function-scoped overlap: inflates graph_validate on every
    // run, so minima cannot mask it and both overlap and sum bounds also fire.
    var bug_min_g: u64 = std.math.maxInt(u64);
    var bug_min_render_side: u64 = std.math.maxInt(u64);
    for (0..runs) |_| {
        var clk: FakeClock = .{};
        var recorder = Recorder.initWithClock(std.testing.io, clk.clock());
        simulateFunctionScopedGraphValidateBug(&recorder, &clk);
        const total = recorder.totalNs();
        try std.testing.expect(recorder.hasOverlap());
        try std.testing.expect(recorder.sumPhaseNs() > total);

        const render_side = recorder.phaseNs(.fingerprint) +
            recorder.phaseNs(.dependency_expand) +
            recorder.phaseNs(.render);
        bug_min_g = @min(bug_min_g, recorder.phaseNs(.graph_validate));
        bug_min_render_side = @min(bug_min_render_side, render_side);
    }
    try std.testing.expect(bug_min_g >= bug_min_render_side);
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

test "renderJson places dependency_expand between fingerprint and render and stage_commit/evidence_state between inventory and checks" {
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
    recorder.start(.evidence_state);
    recorder.stop(.evidence_state);
    recorder.start(.checks);
    recorder.stop(.checks);

    const bytes = try recorder.renderJson(gpa, "html");
    defer gpa.free(bytes);
    const fp_pos = std.mem.indexOf(u8, bytes, "\"fingerprint\"").?;
    const expand_pos = std.mem.indexOf(u8, bytes, "\"dependency_expand\"").?;
    const render_pos = std.mem.indexOf(u8, bytes, "\"render\"").?;
    const inv_pos = std.mem.indexOf(u8, bytes, "\"inventory\"").?;
    const commit_pos = std.mem.indexOf(u8, bytes, "\"stage_commit\"").?;
    const evidence_state_pos = std.mem.indexOf(u8, bytes, "\"evidence_state\"").?;
    const checks_pos = std.mem.indexOf(u8, bytes, "\"checks\"").?;
    try std.testing.expect(fp_pos < expand_pos);
    try std.testing.expect(expand_pos < render_pos);
    try std.testing.expect(render_pos < inv_pos);
    try std.testing.expect(inv_pos < commit_pos);
    try std.testing.expect(commit_pos < evidence_state_pos);
    try std.testing.expect(evidence_state_pos < checks_pos);
}

fn jsonFieldString(json: []const u8, field: []const u8) ![]const u8 {
    var key_buf: [128]u8 = undefined;
    const key = try std.fmt.bufPrint(&key_buf, "\"{s}\": \"", .{field});
    const start = std.mem.indexOf(u8, json, key) orelse return error.MissingField;
    const rest = json[start + key.len ..];
    const end = std.mem.indexOfScalar(u8, rest, '"') orelse return error.MissingQuote;
    return rest[0..end];
}
