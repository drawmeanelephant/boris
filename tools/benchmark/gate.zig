//! Performance regression gate: baseline schema, strict validation, report
//! evaluation, and auditable baseline refresh. Pure std, no external tools.
const std = @import("std");

pub const baseline_format = "boris-benchmark-baseline";
pub const baseline_schema_version: u32 = 1;
pub const supported_corpus_version: u32 = 2;
pub const supported_report_schema_version: u32 = 2;
pub const gate_result_format = "boris-benchmark-gate-result";
pub const gate_result_schema_version: u32 = 1;

pub const HostInfo = struct {
    os: []const u8,
    cpu: []const u8,
    logical_cpus: usize,
};

pub const Provenance = struct {
    updated_at_utc: []const u8,
    commit: []const u8,
    boris_version: []const u8,
    binary_sha256: []const u8,
    zig_version: []const u8,
    optimization: []const u8,
    jobs: usize,
    runs: usize,
    warmup: usize,
    corpus_version: u32,
    measured_hosts: []const HostInfo,
    update_reason: []const u8,
    update_procedure: []const u8,
};

pub const HostAssumptions = struct {
    target_runner: []const u8,
    optimization: []const u8,
    jobs: usize,
    min_runs: usize,
    min_warmup: usize,
    watch_excluded_reason: []const u8,
    wall_time_policy: []const u8,
};

pub const CorpusExpectation = struct {
    profile: []const u8,
    pages: usize,
    sha256: []const u8,
};

pub const RequiredPhases = struct {
    scenario: []const u8,
    phases: []const []const u8,
};

pub const CounterCheck = struct {
    profile: []const u8,
    pages: usize,
    scenario: []const u8,
    metric: []const u8,
    unit: []const u8,
    comparator: []const u8,
    baseline: u64,
    tolerance: u64 = 0,
    tolerance_pct: f64 = 0.0,
};

pub const PhaseRatioCheck = struct {
    id: []const u8,
    profile: []const u8,
    pages: usize,
    numerator_scenario: []const u8,
    numerator_metric: []const u8,
    denominator_scenario: []const u8,
    denominator_metric: []const u8,
    statistic: []const u8,
    unit: []const u8,
    baseline: f64,
    max_multiplier: f64,
    additive_floor: f64 = 0.0,
};

pub const ScalingCheck = struct {
    id: []const u8,
    profile: []const u8,
    small_pages: usize,
    large_pages: usize,
    scenario: []const u8,
    metric: []const u8,
    statistic: []const u8,
    unit: []const u8,
    baseline: f64,
    max_multiplier: f64,
    additive_floor: f64 = 0.0,
};

pub const Baseline = struct {
    format: []const u8,
    schema_version: u32,
    name: []const u8,
    provenance: Provenance,
    host_assumptions: HostAssumptions,
    corpora: []const CorpusExpectation,
    required_phases: []const RequiredPhases,
    counter_checks: []const CounterCheck,
    phase_ratio_checks: []const PhaseRatioCheck,
    scaling_checks: []const ScalingCheck,
};

pub const ReportEnvironment = struct {
    recorded_at_utc: []const u8,
    os: []const u8,
    cpu: []const u8,
    logical_cpus: usize,
    zig: []const u8,
    commit: []const u8,
    git_status: []const u8,
    optimization: []const u8,
    jobs: usize,
};

pub const ReportCorpus = struct {
    profile: []const u8,
    pages: usize,
    sha256: []const u8,
};

pub const ReportSummary = struct {
    profile: []const u8,
    pages: usize,
    scenario: []const u8,
    metric: []const u8,
    n: usize,
    median: f64,
    min: f64,
    max: f64,
};

pub const Report = struct {
    schema_version: u32,
    environment: ReportEnvironment,
    boris_version: []const u8,
    binary_sha256: []const u8,
    corpus_version: u32,
    corpora: []const ReportCorpus,
    runs: usize,
    warmup: usize,
    summaries: []const ReportSummary,
};

pub const EvalOptions = struct {
    ratio_factor_override: ?f64 = null,
    scaling_factor_override: ?f64 = null,
};

pub const UpdateOptions = struct {
    reason: []const u8,
    host_assumptions_runner: ?[]const u8 = null,
    keep_slower: bool = false,
    only_tighten: bool = false,
    allow_dirty: bool = false,
};

pub const CheckOutcome = struct {
    kind: []const u8,
    id: []const u8,
    ok: bool,
    unit: []const u8,
    measured: ?f64 = null,
    baseline: ?f64 = null,
    limit: ?f64 = null,
    detail: []const u8,
};

pub const GateVerdict = struct {
    format: []const u8 = gate_result_format,
    schema_version: u32 = gate_result_schema_version,
    ok: bool,
    baseline_name: []const u8,
    baseline_commit: []const u8,
    report_commit: []const u8,
    report_boris_version: []const u8,
    report_binary_sha256: []const u8,
    report_optimization: []const u8,
    report_runs: usize,
    report_warmup: usize,
    ratio_factor_override: ?f64 = null,
    scaling_factor_override: ?f64 = null,
    total_checks: usize,
    passed_checks: usize,
    failed_checks: usize,
    checks: []const CheckOutcome,
    failures: []const []const u8,
};

pub const UpdateResult = struct {
    json_bytes: []const u8,
    diff_text: []const u8,
};

pub const known_cli_scenarios = [_][]const u8{
    "cold",
    "incremental-leaf",
    "incremental-cascade",
    "incremental-include",
};

pub const known_phases = [_][]const u8{
    "scan",
    "parse",
    "graph_validate",
    "dependency_resolve",
    "fingerprint",
    "dependency_expand",
    "render",
    "heading_harvest",
    "search",
    "link_audit",
    "inventory",
    "checks",
    "claims",
    "touches",
    "proof_pack",
};

pub const known_timing_metrics = [_][]const u8{
    "wall_ms",
    "timings_total_ms",
    "scan_ms",
    "parse_ms",
    "graph_validate_ms",
    "dependency_resolve_ms",
    "fingerprint_ms",
    "dependency_expand_ms",
    "render_ms",
    "heading_harvest_ms",
    "search_ms",
    "link_audit_ms",
    "inventory_ms",
    "checks_ms",
    "claims_ms",
    "touches_ms",
    "proof_pack_ms",
};

pub const count_metrics = [_][]const u8{
    "page_reads",
    "include_reads",
    "link_resolutions",
    "fast_path_hits",
    "dirty_pages",
    "cached_page_skips",
    "output_reads",
    "output_hashes",
    "committed_files",
};

pub const byte_metrics = [_][]const u8{
    "hash_bytes",
    "rendered_html_bytes",
};

pub fn parseBaseline(a: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Baseline) {
    const parsed = std.json.parseFromSlice(Baseline, a, bytes, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = false,
    }) catch return error.InvalidBaselineJson;
    errdefer parsed.deinit();
    try validateBaseline(parsed.value);
    return parsed;
}

pub fn parseReport(a: std.mem.Allocator, bytes: []const u8) !std.json.Parsed(Report) {
    return std.json.parseFromSlice(Report, a, bytes, .{
        .allocate = .alloc_always,
        .ignore_unknown_fields = true,
    }) catch return error.InvalidReportJson;
}

pub fn validateBaseline(b: Baseline) !void {
    if (!std.mem.eql(u8, b.format, baseline_format)) return error.InvalidBaselineFormat;
    if (b.schema_version != baseline_schema_version) return error.UnsupportedBaselineSchema;
    if (isBlank(b.name)) return error.InvalidBaselineMetadata;

    const p = b.provenance;
    if (!isValidUtcTimestamp(p.updated_at_utc)) return error.InvalidProvenance;
    if (!isHexToken(p.commit, 7, 64, false)) return error.InvalidProvenance;
    if (isBlank(p.boris_version)) return error.InvalidProvenance;
    if (!isHexToken(p.binary_sha256, 64, 64, true)) return error.InvalidProvenance;
    if (isBlank(p.zig_version)) return error.InvalidProvenance;
    if (!std.mem.eql(u8, p.optimization, "ReleaseFast")) return error.InvalidProvenance;
    if (p.jobs < 1 or p.jobs > 64) return error.InvalidProvenance;
    if (p.runs < 10 or p.runs > 1000) return error.InvalidProvenance;
    if (p.warmup < 1 or p.warmup > 100) return error.InvalidProvenance;
    if (p.corpus_version != supported_corpus_version) return error.UnsupportedCorpusVersion;
    if (p.measured_hosts.len == 0) return error.InvalidProvenance;
    for (p.measured_hosts) |host| {
        if (isBlank(host.os) or isBlank(host.cpu) or host.logical_cpus == 0) return error.InvalidProvenance;
    }
    if (isBlank(p.update_reason)) return error.InvalidProvenance;
    if (isBlank(p.update_procedure)) return error.InvalidProvenance;

    const ha = b.host_assumptions;
    if (isBlank(ha.target_runner)) return error.InvalidHostAssumptions;
    if (!std.mem.eql(u8, ha.optimization, "ReleaseFast")) return error.InvalidHostAssumptions;
    if (ha.jobs < 1 or ha.jobs > 64 or ha.jobs != p.jobs) return error.InvalidHostAssumptions;
    if (ha.min_runs < 10 or ha.min_runs > 1000 or p.runs < ha.min_runs) return error.InvalidHostAssumptions;
    if (ha.min_warmup < 1 or ha.min_warmup > 100 or p.warmup < ha.min_warmup) return error.InvalidHostAssumptions;
    if (isBlank(ha.watch_excluded_reason)) return error.InvalidHostAssumptions;
    if (isBlank(ha.wall_time_policy)) return error.InvalidHostAssumptions;

    if (b.corpora.len == 0) return error.InvalidBaselineCorpus;
    for (b.corpora, 0..) |c, i| {
        if (!isKnownProfile(c.profile)) return error.InvalidBaselineCorpus;
        if (c.pages < 2 or c.pages > 100_000) return error.InvalidBaselineCorpus;
        if (!isHexToken(c.sha256, 64, 64, true)) return error.InvalidBaselineCorpus;
        for (b.corpora[0..i]) |prev| {
            if (prev.pages == c.pages and std.mem.eql(u8, prev.profile, c.profile)) {
                return error.DuplicateBaselineCorpus;
            }
        }
    }

    if (b.required_phases.len == 0) return error.InvalidRequiredPhases;
    for (b.required_phases, 0..) |rp, i| {
        if (!inList(&known_cli_scenarios, rp.scenario)) return error.InvalidRequiredPhases;
        if (rp.phases.len == 0) return error.InvalidRequiredPhases;
        for (b.required_phases[0..i]) |prev| {
            if (std.mem.eql(u8, prev.scenario, rp.scenario)) return error.InvalidRequiredPhases;
        }
        for (rp.phases, 0..) |phase, j| {
            if (!inList(&known_phases, phase)) return error.InvalidRequiredPhases;
            for (rp.phases[0..j]) |prev_phase| {
                if (std.mem.eql(u8, prev_phase, phase)) return error.InvalidRequiredPhases;
            }
        }
    }

    const total_checks = b.counter_checks.len + b.phase_ratio_checks.len + b.scaling_checks.len;
    if (total_checks == 0) return error.EmptyBaselineChecks;

    for (b.counter_checks) |c| {
        if (!hasCorpus(b.corpora, c.profile, c.pages)) return error.UnknownBaselineCorpusRef;
        if (!inList(&known_cli_scenarios, c.scenario)) return error.InvalidScenario;
        if (inList(&count_metrics, c.metric)) {
            if (!std.mem.eql(u8, c.unit, "count")) return error.InvalidUnit;
        } else if (inList(&byte_metrics, c.metric)) {
            if (!std.mem.eql(u8, c.unit, "bytes")) return error.InvalidUnit;
        } else {
            return error.InvalidMetric;
        }
        if (!std.math.isFinite(c.tolerance_pct) or c.tolerance_pct < 0.0 or c.tolerance_pct > 100.0) {
            return error.InvalidTolerance;
        }
        if (std.mem.eql(u8, c.comparator, "exact")) {
            if (c.tolerance != 0 or c.tolerance_pct != 0.0) return error.InvalidTolerance;
        } else if (!std.mem.eql(u8, c.comparator, "max")) {
            return error.InvalidComparator;
        }
    }

    for (b.phase_ratio_checks, 0..) |rc, i| {
        if (isBlank(rc.id)) return error.InvalidCheckId;
        for (b.phase_ratio_checks[0..i]) |prev| {
            if (std.mem.eql(u8, prev.id, rc.id)) return error.DuplicateCheckId;
        }
        if (!hasCorpus(b.corpora, rc.profile, rc.pages)) return error.UnknownBaselineCorpusRef;
        if (!inList(&known_cli_scenarios, rc.numerator_scenario)) return error.InvalidScenario;
        if (!inList(&known_cli_scenarios, rc.denominator_scenario)) return error.InvalidScenario;
        if (!inList(&known_timing_metrics, rc.numerator_metric)) return error.InvalidMetric;
        if (!inList(&known_timing_metrics, rc.denominator_metric)) return error.InvalidMetric;
        if (!isValidStatistic(rc.statistic)) return error.InvalidStatistic;
        if (!std.mem.eql(u8, rc.unit, "ratio")) return error.InvalidUnit;
        if (!isValidRatioTolerance(rc.baseline, rc.max_multiplier, rc.additive_floor)) return error.InvalidTolerance;
    }

    for (b.scaling_checks, 0..) |sc, i| {
        if (isBlank(sc.id)) return error.InvalidCheckId;
        for (b.scaling_checks[0..i]) |prev| {
            if (std.mem.eql(u8, prev.id, sc.id)) return error.DuplicateCheckId;
        }
        for (b.phase_ratio_checks) |prev| {
            if (std.mem.eql(u8, prev.id, sc.id)) return error.DuplicateCheckId;
        }
        if (sc.small_pages >= sc.large_pages) return error.InvalidScalingPages;
        if (!hasCorpus(b.corpora, sc.profile, sc.small_pages)) return error.UnknownBaselineCorpusRef;
        if (!hasCorpus(b.corpora, sc.profile, sc.large_pages)) return error.UnknownBaselineCorpusRef;
        if (!inList(&known_cli_scenarios, sc.scenario)) return error.InvalidScenario;
        if (!inList(&known_timing_metrics, sc.metric)) return error.InvalidMetric;
        if (!isValidStatistic(sc.statistic)) return error.InvalidStatistic;
        if (!std.mem.eql(u8, sc.unit, "ratio")) return error.InvalidUnit;
        if (!isValidRatioTolerance(sc.baseline, sc.max_multiplier, sc.additive_floor)) return error.InvalidTolerance;
    }
}

pub fn evaluateGate(
    a: std.mem.Allocator,
    baseline: Baseline,
    report: Report,
    opts: EvalOptions,
) !GateVerdict {
    try validateBaseline(baseline);
    if (opts.ratio_factor_override) |f| {
        if (!std.math.isFinite(f) or f <= 0.0) return error.InvalidFactorOverride;
    }
    if (opts.scaling_factor_override) |f| {
        if (!std.math.isFinite(f) or f <= 0.0) return error.InvalidFactorOverride;
    }

    var checks: std.ArrayList(CheckOutcome) = .empty;
    var failures: std.ArrayList([]const u8) = .empty;

    // 1. Report compatibility checks (mode, sampling, schema, corpus version).
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "report-schema-version",
        report.schema_version == supported_report_schema_version,
        "version",
        @floatFromInt(report.schema_version),
        @floatFromInt(supported_report_schema_version),
        try std.fmt.allocPrint(a, "report schema_version={d} (expected {d})", .{ report.schema_version, supported_report_schema_version }),
    );
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "corpus-version",
        report.corpus_version == baseline.provenance.corpus_version,
        "version",
        @floatFromInt(report.corpus_version),
        @floatFromInt(baseline.provenance.corpus_version),
        try std.fmt.allocPrint(a, "corpus_version={d} (expected {d})", .{ report.corpus_version, baseline.provenance.corpus_version }),
    );
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "optimization-mode",
        std.mem.eql(u8, report.environment.optimization, baseline.host_assumptions.optimization),
        "mode",
        null,
        null,
        try std.fmt.allocPrint(a, "optimization={s} (expected {s})", .{ report.environment.optimization, baseline.host_assumptions.optimization }),
    );
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "worker-jobs",
        report.environment.jobs == baseline.host_assumptions.jobs,
        "count",
        @floatFromInt(report.environment.jobs),
        @floatFromInt(baseline.host_assumptions.jobs),
        try std.fmt.allocPrint(a, "jobs={d} (expected {d})", .{ report.environment.jobs, baseline.host_assumptions.jobs }),
    );
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "measured-runs",
        report.runs >= baseline.host_assumptions.min_runs,
        "count",
        @floatFromInt(report.runs),
        @floatFromInt(baseline.host_assumptions.min_runs),
        try std.fmt.allocPrint(a, "runs={d} (minimum {d})", .{ report.runs, baseline.host_assumptions.min_runs }),
    );
    try recordBoolCheck(
        a,
        &checks,
        &failures,
        "precondition",
        "warmup-runs",
        report.warmup >= baseline.host_assumptions.min_warmup,
        "count",
        @floatFromInt(report.warmup),
        @floatFromInt(baseline.host_assumptions.min_warmup),
        try std.fmt.allocPrint(a, "warmup={d} (minimum {d})", .{ report.warmup, baseline.host_assumptions.min_warmup }),
    );

    // 2. Corpus digest verification.
    for (baseline.corpora) |expected| {
        const id = try std.fmt.allocPrint(a, "corpus-{s}-{d}", .{ expected.profile, expected.pages });
        if (findReportCorpus(report.corpora, expected.profile, expected.pages)) |actual| {
            const match = std.mem.eql(u8, actual.sha256, expected.sha256);
            try recordBoolCheck(
                a,
                &checks,
                &failures,
                "corpus",
                id,
                match,
                "sha256",
                null,
                null,
                if (match)
                    try std.fmt.allocPrint(a, "sha256 matches ({s})", .{expected.sha256[0..12]})
                else
                    try std.fmt.allocPrint(a, "sha256 mismatch: got {s}, expected {s}", .{ actual.sha256, expected.sha256 }),
            );
        } else {
            try recordBoolCheck(
                a,
                &checks,
                &failures,
                "corpus",
                id,
                false,
                "sha256",
                null,
                null,
                try std.fmt.allocPrint(a, "missing corpus {s}:{d} from report", .{ expected.profile, expected.pages }),
            );
        }
    }

    // 3. Required phase presence across every baseline corpus and scenario.
    for (baseline.corpora) |corpus| {
        for (baseline.required_phases) |rp| {
            var missing: std.ArrayList([]const u8) = .empty;
            for (rp.phases) |phase| {
                const metric = try std.fmt.allocPrint(a, "{s}_ms", .{phase});
                const summary = findSummary(report.summaries, corpus.profile, corpus.pages, rp.scenario, metric);
                if (summary == null or summary.?.n < report.runs) {
                    try missing.append(a, phase);
                }
            }
            const id = try std.fmt.allocPrint(a, "phases-{s}-{d}-{s}", .{ corpus.profile, corpus.pages, rp.scenario });
            const ok = missing.items.len == 0;
            const detail = if (ok)
                try std.fmt.allocPrint(a, "all {d} required phases present (n={d})", .{ rp.phases.len, report.runs })
            else
                try std.fmt.allocPrint(a, "missing or under-sampled phases: {s}", .{try joinStrings(a, missing.items, ", ")});
            try recordBoolCheck(a, &checks, &failures, "required_phases", id, ok, "count", @floatFromInt(rp.phases.len - missing.items.len), @floatFromInt(rp.phases.len), detail);
        }
    }

    // 4. Deterministic counter and byte-size invariants.
    for (baseline.counter_checks) |c| {
        const id = try std.fmt.allocPrint(a, "{s}-{d}-{s}-{s}", .{ c.profile, c.pages, c.scenario, c.metric });
        const summary = findSummary(report.summaries, c.profile, c.pages, c.scenario, c.metric);
        if (summary == null or summary.?.n < report.runs) {
            const detail = try std.fmt.allocPrint(a, "missing or under-sampled metric {s} for {s}:{d} {s}", .{ c.metric, c.profile, c.pages, c.scenario });
            try checks.append(a, .{ .kind = "counter", .id = id, .ok = false, .unit = c.unit, .baseline = @floatFromInt(c.baseline), .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[counter] {s}: {s}", .{ id, detail }));
            continue;
        }
        const s = summary.?;
        const base_f: f64 = @floatFromInt(c.baseline);
        if (std.mem.eql(u8, c.comparator, "exact")) {
            const ok = s.min == base_f and s.max == base_f;
            const detail = if (ok)
                try std.fmt.allocPrint(a, "exact={d:.0} {s}", .{ s.max, c.unit })
            else
                try std.fmt.allocPrint(a, "got min={d:.0} max={d:.0}, expected exact={d} {s}", .{ s.min, s.max, c.baseline, c.unit });
            try checks.append(a, .{
                .kind = "counter",
                .id = id,
                .ok = ok,
                .unit = c.unit,
                .measured = s.max,
                .baseline = base_f,
                .limit = base_f,
                .detail = detail,
            });
            if (!ok) try failures.append(a, try std.fmt.allocPrint(a, "[counter] {s}: {s}", .{ id, detail }));
        } else {
            const limit = counterMaxLimit(c);
            const ok = s.max <= limit;
            const detail = try std.fmt.allocPrint(
                a,
                "max={d:.0} {s} (baseline={d}, limit={d:.0})",
                .{ s.max, c.unit, c.baseline, limit },
            );
            try checks.append(a, .{
                .kind = "counter",
                .id = id,
                .ok = ok,
                .unit = c.unit,
                .measured = s.max,
                .baseline = base_f,
                .limit = limit,
                .detail = detail,
            });
            if (!ok) try failures.append(a, try std.fmt.allocPrint(a, "[counter] {s}: {s}", .{ id, detail }));
        }
    }

    // 5. Within-run dimensionless phase ratios.
    for (baseline.phase_ratio_checks) |rc| {
        const num_s = findSummary(report.summaries, rc.profile, rc.pages, rc.numerator_scenario, rc.numerator_metric);
        const den_s = findSummary(report.summaries, rc.profile, rc.pages, rc.denominator_scenario, rc.denominator_metric);
        if (num_s == null or den_s == null or num_s.?.n < report.runs or den_s.?.n < report.runs) {
            const detail = try std.fmt.allocPrint(
                a,
                "missing summary for {s}.{s} / {s}.{s} ({s}:{d})",
                .{ rc.numerator_scenario, rc.numerator_metric, rc.denominator_scenario, rc.denominator_metric, rc.profile, rc.pages },
            );
            try checks.append(a, .{ .kind = "phase_ratio", .id = rc.id, .ok = false, .unit = rc.unit, .baseline = rc.baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[phase_ratio] {s}: {s}", .{ rc.id, detail }));
            continue;
        }
        const num = summaryStat(num_s.?, rc.statistic);
        const den = summaryStat(den_s.?, rc.statistic);
        if (den <= 0.0) {
            const detail = try std.fmt.allocPrint(a, "denominator {s}.{s} ({s}) is <= 0 ({d:.6})", .{ rc.denominator_scenario, rc.denominator_metric, rc.statistic, den });
            try checks.append(a, .{ .kind = "phase_ratio", .id = rc.id, .ok = false, .unit = rc.unit, .baseline = rc.baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[phase_ratio] {s}: {s}", .{ rc.id, detail }));
            continue;
        }
        const measured = num / den;
        const limit = ratioLimit(rc.baseline, rc.max_multiplier, rc.additive_floor, opts.ratio_factor_override);
        const ok = measured <= limit;
        const cmp = if (ok) "<=" else ">";
        const detail = try std.fmt.allocPrint(
            a,
            "ratio={d:.4} ({d:.3}ms / {d:.3}ms, {s}) {s} limit={d:.4} (baseline={d:.4}, mult={d:.2}x, floor={d:.4})",
            .{ measured, num, den, rc.statistic, cmp, limit, rc.baseline, rc.max_multiplier, rc.additive_floor },
        );
        try checks.append(a, .{
            .kind = "phase_ratio",
            .id = rc.id,
            .ok = ok,
            .unit = rc.unit,
            .measured = measured,
            .baseline = rc.baseline,
            .limit = limit,
            .detail = detail,
        });
        if (!ok) try failures.append(a, try std.fmt.allocPrint(a, "[phase_ratio] {s}: {s}", .{ rc.id, detail }));
    }

    // 6. Within-run multi-size scaling ratios.
    for (baseline.scaling_checks) |sc| {
        const small_s = findSummary(report.summaries, sc.profile, sc.small_pages, sc.scenario, sc.metric);
        const large_s = findSummary(report.summaries, sc.profile, sc.large_pages, sc.scenario, sc.metric);
        if (small_s == null or large_s == null or small_s.?.n < report.runs or large_s.?.n < report.runs) {
            const detail = try std.fmt.allocPrint(
                a,
                "missing summary for {s} {s} ({s}:{d} -> {d})",
                .{ sc.scenario, sc.metric, sc.profile, sc.small_pages, sc.large_pages },
            );
            try checks.append(a, .{ .kind = "scaling", .id = sc.id, .ok = false, .unit = sc.unit, .baseline = sc.baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[scaling] {s}: {s}", .{ sc.id, detail }));
            continue;
        }
        const small_val = summaryStat(small_s.?, sc.statistic);
        const large_val = summaryStat(large_s.?, sc.statistic);
        if (small_val <= 0.0) {
            const detail = try std.fmt.allocPrint(a, "small-corpus denominator ({d}p) is <= 0 ({d:.6})", .{ sc.small_pages, small_val });
            try checks.append(a, .{ .kind = "scaling", .id = sc.id, .ok = false, .unit = sc.unit, .baseline = sc.baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[scaling] {s}: {s}", .{ sc.id, detail }));
            continue;
        }
        const measured = large_val / small_val;
        const limit = ratioLimit(sc.baseline, sc.max_multiplier, sc.additive_floor, opts.scaling_factor_override);
        const ok = measured <= limit;
        const cmp = if (ok) "<=" else ">";
        const detail = try std.fmt.allocPrint(
            a,
            "scale={d:.2}x ({d:.3}ms @ {d}p / {d:.3}ms @ {d}p, {s}) {s} limit={d:.2}x (baseline={d:.2}x, mult={d:.2}x, floor={d:.2}x)",
            .{ measured, large_val, sc.large_pages, small_val, sc.small_pages, sc.statistic, cmp, limit, sc.baseline, sc.max_multiplier, sc.additive_floor },
        );
        try checks.append(a, .{
            .kind = "scaling",
            .id = sc.id,
            .ok = ok,
            .unit = sc.unit,
            .measured = measured,
            .baseline = sc.baseline,
            .limit = limit,
            .detail = detail,
        });
        if (!ok) try failures.append(a, try std.fmt.allocPrint(a, "[scaling] {s}: {s}", .{ sc.id, detail }));
    }

    var passed: usize = 0;
    for (checks.items) |ch| {
        if (ch.ok) passed += 1;
    }

    return .{
        .ok = failures.items.len == 0,
        .baseline_name = baseline.name,
        .baseline_commit = baseline.provenance.commit,
        .report_commit = report.environment.commit,
        .report_boris_version = report.boris_version,
        .report_binary_sha256 = report.binary_sha256,
        .report_optimization = report.environment.optimization,
        .report_runs = report.runs,
        .report_warmup = report.warmup,
        .ratio_factor_override = opts.ratio_factor_override,
        .scaling_factor_override = opts.scaling_factor_override,
        .total_checks = checks.items.len,
        .passed_checks = passed,
        .failed_checks = checks.items.len - passed,
        .checks = try checks.toOwnedSlice(a),
        .failures = try failures.toOwnedSlice(a),
    };
}

pub fn formatVerdict(a: std.mem.Allocator, v: GateVerdict) ![]const u8 {
    var buf: std.ArrayList(u8) = .empty;
    try appendFmt(a, &buf, "benchmark-gate: baseline={s} (commit={s}) vs report (commit={s}, mode={s}, runs={d}, warmup={d})\n", .{
        v.baseline_name,
        shortToken(v.baseline_commit, 12),
        shortToken(v.report_commit, 12),
        v.report_optimization,
        v.report_runs,
        v.report_warmup,
    });
    if (v.ratio_factor_override) |f| {
        try appendFmt(a, &buf, "benchmark-gate: ratio_factor_override={d:.4}\n", .{f});
    }
    if (v.scaling_factor_override) |f| {
        try appendFmt(a, &buf, "benchmark-gate: scaling_factor_override={d:.4}\n", .{f});
    }
    for (v.checks) |ch| {
        const status = if (ch.ok) "PASS" else "FAIL";
        try appendFmt(a, &buf, "  [{s}] ({s}) {s}: {s}\n", .{ status, ch.kind, ch.id, ch.detail });
    }
    if (v.ok) {
        try appendFmt(a, &buf, "benchmark-gate: PASS ({d}/{d} checks passed)\n", .{ v.passed_checks, v.total_checks });
    } else {
        try appendFmt(a, &buf, "benchmark-gate: FAIL ({d} of {d} checks failed):\n", .{ v.failed_checks, v.total_checks });
        for (v.failures) |f| {
            try appendFmt(a, &buf, "  - {s}\n", .{f});
        }
    }
    return buf.toOwnedSlice(a);
}

pub fn updateBaselineFromReport(
    a: std.mem.Allocator,
    existing: Baseline,
    report: Report,
    opts: UpdateOptions,
) !UpdateResult {
    try validateBaseline(existing);
    if (isBlank(opts.reason)) return error.MissingUpdateReason;
    if (opts.keep_slower and opts.only_tighten) return error.ConflictingUpdateModes;
    if (report.schema_version != supported_report_schema_version) return error.UnsupportedReportSchema;
    if (report.corpus_version != supported_corpus_version) return error.UnsupportedCorpusVersion;
    if (!std.mem.eql(u8, report.environment.optimization, "ReleaseFast")) return error.NonReleaseFastReport;
    if (report.environment.jobs != existing.host_assumptions.jobs) return error.MismatchedJobs;
    if (report.runs < existing.host_assumptions.min_runs or report.warmup < existing.host_assumptions.min_warmup) {
        return error.UnderSampledReport;
    }
    if (!opts.allow_dirty and !isBlank(report.environment.git_status)) {
        return error.DirtyCheckoutReport;
    }

    var diff: std.ArrayList(u8) = .empty;
    try appendFmt(a, &diff, "baseline refresh ({s}): commit {s} -> {s}\n", .{
        existing.name,
        shortToken(existing.provenance.commit, 12),
        shortToken(report.environment.commit, 12),
    });

    // Update corpora digests.
    var new_corpora = try a.alloc(CorpusExpectation, existing.corpora.len);
    for (existing.corpora, 0..) |c, i| {
        const found = findReportCorpus(report.corpora, c.profile, c.pages) orelse return error.MissingCorpusInReport;
        new_corpora[i] = .{
            .profile = c.profile,
            .pages = c.pages,
            .sha256 = found.sha256,
        };
        if (!std.mem.eql(u8, c.sha256, found.sha256)) {
            try appendFmt(a, &diff, "  corpus {s}:{d} sha256: {s} -> {s}\n", .{ c.profile, c.pages, shortToken(c.sha256, 12), shortToken(found.sha256, 12) });
        }
    }

    // Update measured_hosts list.
    const report_host: HostInfo = .{
        .os = report.environment.os,
        .cpu = report.environment.cpu,
        .logical_cpus = report.environment.logical_cpus,
    };
    var hosts: std.ArrayList(HostInfo) = .empty;
    if (opts.keep_slower) {
        var already_present = false;
        for (existing.provenance.measured_hosts) |h| {
            try hosts.append(a, h);
            if (std.mem.eql(u8, h.os, report_host.os) and std.mem.eql(u8, h.cpu, report_host.cpu) and h.logical_cpus == report_host.logical_cpus) {
                already_present = true;
            }
        }
        if (!already_present) try hosts.append(a, report_host);
    } else {
        try hosts.append(a, report_host);
    }

    // Update counter checks.
    var new_counters = try a.alloc(CounterCheck, existing.counter_checks.len);
    for (existing.counter_checks, 0..) |c, i| {
        const s = findSummary(report.summaries, c.profile, c.pages, c.scenario, c.metric) orelse return error.MissingMetricInReport;
        if (s.n < report.runs) return error.UnderSampledReport;
        if (s.max < 0.0 or !std.math.isFinite(s.max)) return error.InvalidMeasuredValue;
        const measured: u64 = @intFromFloat(@round(s.max));
        const next_val: u64 = if (opts.keep_slower)
            @max(c.baseline, measured)
        else if (opts.only_tighten)
            @min(c.baseline, measured)
        else
            measured;
        new_counters[i] = c;
        new_counters[i].baseline = next_val;
        if (next_val != c.baseline) {
            try appendFmt(a, &diff, "  counter {s}:{d} {s}.{s}: {d} -> {d} ({s})\n", .{ c.profile, c.pages, c.scenario, c.metric, c.baseline, next_val, c.unit });
        }
    }

    // Update phase ratio checks.
    var new_ratios = try a.alloc(PhaseRatioCheck, existing.phase_ratio_checks.len);
    for (existing.phase_ratio_checks, 0..) |rc, i| {
        const num_s = findSummary(report.summaries, rc.profile, rc.pages, rc.numerator_scenario, rc.numerator_metric) orelse return error.MissingMetricInReport;
        const den_s = findSummary(report.summaries, rc.profile, rc.pages, rc.denominator_scenario, rc.denominator_metric) orelse return error.MissingMetricInReport;
        if (num_s.n < report.runs or den_s.n < report.runs) return error.UnderSampledReport;
        const num = summaryStat(num_s, rc.statistic);
        const den = summaryStat(den_s, rc.statistic);
        if (den <= 0.0 or num < 0.0) return error.InvalidMeasuredValue;
        const measured = roundRatio(num / den);
        const next_val: f64 = if (opts.keep_slower)
            @max(rc.baseline, measured)
        else if (opts.only_tighten)
            @min(rc.baseline, measured)
        else
            measured;
        new_ratios[i] = rc;
        new_ratios[i].baseline = next_val;
        if (next_val != rc.baseline) {
            try appendFmt(a, &diff, "  phase_ratio {s}: {d:.4} -> {d:.4}\n", .{ rc.id, rc.baseline, next_val });
        }
    }

    // Update scaling checks.
    var new_scaling = try a.alloc(ScalingCheck, existing.scaling_checks.len);
    for (existing.scaling_checks, 0..) |sc, i| {
        const small_s = findSummary(report.summaries, sc.profile, sc.small_pages, sc.scenario, sc.metric) orelse return error.MissingMetricInReport;
        const large_s = findSummary(report.summaries, sc.profile, sc.large_pages, sc.scenario, sc.metric) orelse return error.MissingMetricInReport;
        if (small_s.n < report.runs or large_s.n < report.runs) return error.UnderSampledReport;
        const small_val = summaryStat(small_s, sc.statistic);
        const large_val = summaryStat(large_s, sc.statistic);
        if (small_val <= 0.0 or large_val < 0.0) return error.InvalidMeasuredValue;
        const measured = roundRatio(large_val / small_val);
        const next_val: f64 = if (opts.keep_slower)
            @max(sc.baseline, measured)
        else if (opts.only_tighten)
            @min(sc.baseline, measured)
        else
            measured;
        new_scaling[i] = sc;
        new_scaling[i].baseline = next_val;
        if (next_val != sc.baseline) {
            try appendFmt(a, &diff, "  scaling {s}: {d:.4} -> {d:.4}\n", .{ sc.id, sc.baseline, next_val });
        }
    }

    var new_assumptions = existing.host_assumptions;
    if (opts.host_assumptions_runner) |runner| {
        if (isBlank(runner)) return error.InvalidHostAssumptions;
        new_assumptions.target_runner = runner;
    }

    const updated: Baseline = .{
        .format = existing.format,
        .schema_version = existing.schema_version,
        .name = existing.name,
        .provenance = .{
            .updated_at_utc = report.environment.recorded_at_utc,
            .commit = report.environment.commit,
            .boris_version = report.boris_version,
            .binary_sha256 = report.binary_sha256,
            .zig_version = report.environment.zig,
            .optimization = report.environment.optimization,
            .jobs = report.environment.jobs,
            .runs = report.runs,
            .warmup = report.warmup,
            .corpus_version = report.corpus_version,
            .measured_hosts = try hosts.toOwnedSlice(a),
            .update_reason = opts.reason,
            .update_procedure = existing.provenance.update_procedure,
        },
        .host_assumptions = new_assumptions,
        .corpora = new_corpora,
        .required_phases = existing.required_phases,
        .counter_checks = new_counters,
        .phase_ratio_checks = new_ratios,
        .scaling_checks = new_scaling,
    };
    try validateBaseline(updated);

    const raw_json = try std.json.Stringify.valueAlloc(a, updated, .{ .whitespace = .indent_2 });
    const with_newline = try std.fmt.allocPrint(a, "{s}\n", .{raw_json});
    return .{
        .json_bytes = with_newline,
        .diff_text = try diff.toOwnedSlice(a),
    };
}

fn counterMaxLimit(c: CounterCheck) f64 {
    const base_f: f64 = @floatFromInt(c.baseline);
    const tol_f: f64 = @floatFromInt(c.tolerance);
    const pct_margin = @floor(base_f * c.tolerance_pct / 100.0);
    return base_f + tol_f + pct_margin;
}

fn ratioLimit(baseline: f64, max_multiplier: f64, additive_floor: f64, override: ?f64) f64 {
    if (override) |f| return baseline * f;
    return baseline * max_multiplier + additive_floor;
}

fn roundRatio(v: f64) f64 {
    const rounded = @round(v * 10000.0) / 10000.0;
    return if (rounded < 0.0001) 0.0001 else rounded;
}

fn summaryStat(s: ReportSummary, statistic: []const u8) f64 {
    if (std.mem.eql(u8, statistic, "min")) return s.min;
    return s.median;
}

fn findReportCorpus(corpora: []const ReportCorpus, profile: []const u8, pages: usize) ?ReportCorpus {
    for (corpora) |c| {
        if (c.pages == pages and std.mem.eql(u8, c.profile, profile)) return c;
    }
    return null;
}

fn findSummary(summaries: []const ReportSummary, profile: []const u8, pages: usize, scenario: []const u8, metric: []const u8) ?ReportSummary {
    for (summaries) |s| {
        if (s.pages == pages and
            std.mem.eql(u8, s.profile, profile) and
            std.mem.eql(u8, s.scenario, scenario) and
            std.mem.eql(u8, s.metric, metric))
        {
            return s;
        }
    }
    return null;
}

fn recordBoolCheck(
    a: std.mem.Allocator,
    checks: *std.ArrayList(CheckOutcome),
    failures: *std.ArrayList([]const u8),
    kind: []const u8,
    id: []const u8,
    ok: bool,
    unit: []const u8,
    measured: ?f64,
    baseline: ?f64,
    detail: []const u8,
) !void {
    try checks.append(a, .{
        .kind = kind,
        .id = id,
        .ok = ok,
        .unit = unit,
        .measured = measured,
        .baseline = baseline,
        .limit = baseline,
        .detail = detail,
    });
    if (!ok) {
        try failures.append(a, try std.fmt.allocPrint(a, "[{s}] {s}: {s}", .{ kind, id, detail }));
    }
}

fn appendFmt(a: std.mem.Allocator, buf: *std.ArrayList(u8), comptime fmt: []const u8, args: anytype) !void {
    const piece = try std.fmt.allocPrint(a, fmt, args);
    try buf.appendSlice(a, piece);
}

fn joinStrings(a: std.mem.Allocator, items: []const []const u8, sep: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (items, 0..) |item, i| {
        if (i > 0) try out.appendSlice(a, sep);
        try out.appendSlice(a, item);
    }
    return out.toOwnedSlice(a);
}

fn shortToken(s: []const u8, max_len: usize) []const u8 {
    return if (s.len > max_len) s[0..max_len] else s;
}

fn isBlank(s: []const u8) bool {
    return std.mem.trim(u8, s, " \t\r\n").len == 0;
}

fn isKnownProfile(profile: []const u8) bool {
    return std.mem.eql(u8, profile, "parent") or std.mem.eql(u8, profile, "full-nav");
}

fn isValidStatistic(stat: []const u8) bool {
    return std.mem.eql(u8, stat, "median") or std.mem.eql(u8, stat, "min");
}

fn isValidRatioTolerance(baseline: f64, max_multiplier: f64, additive_floor: f64) bool {
    if (!std.math.isFinite(baseline) or baseline <= 0.0) return false;
    if (!std.math.isFinite(max_multiplier) or max_multiplier < 1.0 or max_multiplier > 20.0) return false;
    if (!std.math.isFinite(additive_floor) or additive_floor < 0.0) return false;
    return true;
}

fn hasCorpus(corpora: []const CorpusExpectation, profile: []const u8, pages: usize) bool {
    for (corpora) |c| {
        if (c.pages == pages and std.mem.eql(u8, c.profile, profile)) return true;
    }
    return false;
}

fn inList(list: []const []const u8, needle: []const u8) bool {
    for (list) |item| {
        if (std.mem.eql(u8, item, needle)) return true;
    }
    return false;
}

fn isHexToken(s: []const u8, min_len: usize, max_len: usize, lowercase_only: bool) bool {
    if (s.len < min_len or s.len > max_len) return false;
    for (s) |ch| {
        const is_digit = ch >= '0' and ch <= '9';
        const is_lower = ch >= 'a' and ch <= 'f';
        const is_upper = ch >= 'A' and ch <= 'F';
        if (!(is_digit or is_lower or (!lowercase_only and is_upper))) return false;
    }
    return true;
}

fn isValidUtcTimestamp(s: []const u8) bool {
    if (s.len != 20) return false;
    if (s[4] != '-' or s[7] != '-' or s[10] != 'T' or s[13] != ':' or s[16] != ':' or s[19] != 'Z') return false;
    const digit_indices = [_]usize{ 0, 1, 2, 3, 5, 6, 8, 9, 11, 12, 14, 15, 17, 18 };
    for (digit_indices) |idx| {
        if (s[idx] < '0' or s[idx] > '9') return false;
    }
    const month = parseTwoDigits(s[5], s[6]);
    const day = parseTwoDigits(s[8], s[9]);
    const hour = parseTwoDigits(s[11], s[12]);
    const minute = parseTwoDigits(s[14], s[15]);
    const second = parseTwoDigits(s[17], s[18]);
    return month >= 1 and month <= 12 and
        day >= 1 and day <= 31 and
        hour <= 23 and minute <= 59 and second <= 60;
}

fn parseTwoDigits(hi: u8, lo: u8) u8 {
    return (hi - '0') * 10 + (lo - '0');
}

// --- tests ------------------------------------------------------------------

const sample_sha_50 = "76eb1292eb97bb170c73daf228b2c035863dc3fb95fbea0f590d077caf211bc7";
const sample_sha_500 = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa";
const sample_bin_sha = "a4455b38ff67f5b33e0c6a4315c47dd27ea6250e0e666bfce397ba492573e56b";

const valid_baseline_json =
    \\{
    \\  "format": "boris-benchmark-baseline",
    \\  "schema_version": 1,
    \\  "name": "test-gate-v1",
    \\  "provenance": {
    \\    "updated_at_utc": "2026-12-09T01:00:00Z",
    \\    "commit": "a9096ecd7d4e5fc4430a5ad0605ac411abdacc33",
    \\    "boris_version": "boris/2026.12.0",
    \\    "binary_sha256": "a4455b38ff67f5b33e0c6a4315c47dd27ea6250e0e666bfce397ba492573e56b",
    \\    "zig_version": "0.17.1",
    \\    "optimization": "ReleaseFast",
    \\    "jobs": 1,
    \\    "runs": 10,
    \\    "warmup": 2,
    \\    "corpus_version": 2,
    \\    "measured_hosts": [
    \\      { "os": "Linux x86_64", "cpu": "AMD EPYC", "logical_cpus": 4 }
    \\    ],
    \\    "update_reason": "Initial test baseline",
    \\    "update_procedure": "Run boris-benchmark update-baseline on a clean ReleaseFast checkout."
    \\  },
    \\  "host_assumptions": {
    \\    "target_runner": "ubuntu-latest",
    \\    "optimization": "ReleaseFast",
    \\    "jobs": 1,
    \\    "min_runs": 10,
    \\    "min_warmup": 2,
    \\    "watch_excluded_reason": "watch-edit excluded due to polling jitter and no --timings output",
    \\    "wall_time_policy": "No absolute host wall-time assertions; gate uses counters and within-run ratios."
    \\  },
    \\  "corpora": [
    \\    { "profile": "parent", "pages": 50, "sha256": "76eb1292eb97bb170c73daf228b2c035863dc3fb95fbea0f590d077caf211bc7" },
    \\    { "profile": "parent", "pages": 500, "sha256": "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa" }
    \\  ],
    \\  "required_phases": [
    \\    { "scenario": "cold", "phases": ["parse", "render", "proof_pack"] },
    \\    { "scenario": "incremental-leaf", "phases": ["fingerprint", "dependency_expand", "render"] }
    \\  ],
    \\  "counter_checks": [
    \\    { "profile": "parent", "pages": 500, "scenario": "cold", "metric": "page_reads", "unit": "count", "comparator": "exact", "baseline": 500, "tolerance": 0 },
    \\    { "profile": "parent", "pages": 500, "scenario": "cold", "metric": "output_reads", "unit": "count", "comparator": "max", "baseline": 2015, "tolerance": 0 },
    \\    { "profile": "parent", "pages": 500, "scenario": "cold", "metric": "rendered_html_bytes", "unit": "bytes", "comparator": "exact", "baseline": 450000, "tolerance": 0 },
    \\    { "profile": "parent", "pages": 500, "scenario": "cold", "metric": "hash_bytes", "unit": "bytes", "comparator": "max", "baseline": 617221, "tolerance": 0, "tolerance_pct": 5.0 },
    \\    { "profile": "parent", "pages": 500, "scenario": "incremental-leaf", "metric": "dirty_pages", "unit": "count", "comparator": "exact", "baseline": 1, "tolerance": 0 }
    \\  ],
    \\  "phase_ratio_checks": [
    \\    {
    \\      "id": "parent-500-cold-proof-pack-vs-render",
    \\      "profile": "parent",
    \\      "pages": 500,
    \\      "numerator_scenario": "cold",
    \\      "numerator_metric": "proof_pack_ms",
    \\      "denominator_scenario": "cold",
    \\      "denominator_metric": "render_ms",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 0.0700,
    \\      "max_multiplier": 3.0,
    \\      "additive_floor": 0.0500
    \\    },
    \\    {
    \\      "id": "parent-500-leaf-render-vs-cold-render",
    \\      "profile": "parent",
    \\      "pages": 500,
    \\      "numerator_scenario": "incremental-leaf",
    \\      "numerator_metric": "render_ms",
    \\      "denominator_scenario": "cold",
    \\      "denominator_metric": "render_ms",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 0.0060,
    \\      "max_multiplier": 3.0,
    \\      "additive_floor": 0.0800
    \\    }
    \\  ],
    \\  "scaling_checks": [
    \\    {
    \\      "id": "parent-cold-render-50-to-500",
    \\      "profile": "parent",
    \\      "small_pages": 50,
    \\      "large_pages": 500,
    \\      "scenario": "cold",
    \\      "metric": "render_ms",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 12.0,
    \\      "max_multiplier": 2.5,
    \\      "additive_floor": 10.0
    \\    }
    \\  ]
    \\}
;

fn makePassingReport(a: std.mem.Allocator) !Report {
    return .{
        .schema_version = 2,
        .environment = .{
            .recorded_at_utc = "2026-12-09T02:00:00Z",
            .os = "Darwin arm64",
            .cpu = "Apple M4",
            .logical_cpus = 10,
            .zig = "0.17.1",
            .commit = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb",
            .git_status = "",
            .optimization = "ReleaseFast",
            .jobs = 1,
        },
        .boris_version = "boris/2026.12.0",
        .binary_sha256 = sample_bin_sha,
        .corpus_version = 2,
        .corpora = try a.dupe(ReportCorpus, &.{
            .{ .profile = "parent", .pages = 50, .sha256 = sample_sha_50 },
            .{ .profile = "parent", .pages = 500, .sha256 = sample_sha_500 },
        }),
        .runs = 10,
        .warmup = 2,
        .summaries = try a.dupe(ReportSummary, &.{
            .{ .profile = "parent", .pages = 50, .scenario = "cold", .metric = "parse_ms", .n = 10, .median = 1.0, .min = 0.9, .max = 1.2 },
            .{ .profile = "parent", .pages = 50, .scenario = "cold", .metric = "render_ms", .n = 10, .median = 6.0, .min = 5.5, .max = 7.0 },
            .{ .profile = "parent", .pages = 50, .scenario = "cold", .metric = "proof_pack_ms", .n = 10, .median = 1.0, .min = 0.9, .max = 1.1 },
            .{ .profile = "parent", .pages = 50, .scenario = "incremental-leaf", .metric = "fingerprint_ms", .n = 10, .median = 1.4, .min = 1.3, .max = 1.6 },
            .{ .profile = "parent", .pages = 50, .scenario = "incremental-leaf", .metric = "dependency_expand_ms", .n = 10, .median = 0.01, .min = 0.008, .max = 0.015 },
            .{ .profile = "parent", .pages = 50, .scenario = "incremental-leaf", .metric = "render_ms", .n = 10, .median = 0.25, .min = 0.2, .max = 0.3 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "parse_ms", .n = 10, .median = 12.0, .min = 10.0, .max = 14.0 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "render_ms", .n = 10, .median = 72.0, .min = 60.0, .max = 90.0 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "proof_pack_ms", .n = 10, .median = 5.0, .min = 4.6, .max = 6.0 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "page_reads", .n = 10, .median = 500, .min = 500, .max = 500 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "output_reads", .n = 10, .median = 2015, .min = 2015, .max = 2015 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "rendered_html_bytes", .n = 10, .median = 450000, .min = 450000, .max = 450000 },
            .{ .profile = "parent", .pages = 500, .scenario = "cold", .metric = "hash_bytes", .n = 10, .median = 625000, .min = 625000, .max = 625000 },
            .{ .profile = "parent", .pages = 500, .scenario = "incremental-leaf", .metric = "fingerprint_ms", .n = 10, .median = 18.0, .min = 15.0, .max = 22.0 },
            .{ .profile = "parent", .pages = 500, .scenario = "incremental-leaf", .metric = "dependency_expand_ms", .n = 10, .median = 0.05, .min = 0.04, .max = 0.07 },
            .{ .profile = "parent", .pages = 500, .scenario = "incremental-leaf", .metric = "render_ms", .n = 10, .median = 0.4, .min = 0.35, .max = 0.6 },
            .{ .profile = "parent", .pages = 500, .scenario = "incremental-leaf", .metric = "dirty_pages", .n = 10, .median = 1, .min = 1, .max = 1 },
        }),
    };
}

test "baseline parses valid JSON and passes matching report" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);
    const report = try makePassingReport(a);
    const verdict = try evaluateGate(a, parsed.value, report, .{});
    try std.testing.expect(verdict.ok);
    try std.testing.expectEqual(@as(usize, 0), verdict.failed_checks);
    try std.testing.expectEqual(verdict.total_checks, verdict.passed_checks);

    const text = try formatVerdict(a, verdict);
    try std.testing.expect(std.mem.indexOf(u8, text, "benchmark-gate: PASS") != null);
}

test "baseline validation rejects malformed provenance, host assumptions, units, and tolerances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Unknown top-level field must fail closed.
    const unknown_field = try std.mem.replaceOwned(u8, a, valid_baseline_json, "\"name\": \"test-gate-v1\",", "\"name\": \"test-gate-v1\", \"bogus\": 1,");
    try std.testing.expectError(error.InvalidBaselineJson, parseBaseline(a, unknown_field));

    const parsed = try parseBaseline(a, valid_baseline_json);
    const base = parsed.value;

    // Bad format / schema.
    var bad = base;
    bad.format = "wrong";
    try std.testing.expectError(error.InvalidBaselineFormat, validateBaseline(bad));

    bad = base;
    bad.schema_version = 99;
    try std.testing.expectError(error.UnsupportedBaselineSchema, validateBaseline(bad));

    // Malformed provenance cases.
    bad = base;
    bad.provenance.updated_at_utc = "2026-12-09 01:00:00";
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.binary_sha256 = "not-a-sha";
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.optimization = "Debug";
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.update_reason = "   ";
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.update_procedure = "";
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.measured_hosts = &.{};
    try std.testing.expectError(error.InvalidProvenance, validateBaseline(bad));

    bad = base;
    bad.provenance.corpus_version = 1;
    try std.testing.expectError(error.UnsupportedCorpusVersion, validateBaseline(bad));

    // Malformed host assumptions.
    bad = base;
    bad.host_assumptions.jobs = 4;
    try std.testing.expectError(error.InvalidHostAssumptions, validateBaseline(bad));

    bad = base;
    bad.host_assumptions.watch_excluded_reason = "";
    try std.testing.expectError(error.InvalidHostAssumptions, validateBaseline(bad));

    // Exact comparator with nonzero tolerance must fail.
    bad = base;
    var bad_counters = try a.dupe(CounterCheck, base.counter_checks);
    bad_counters[0].tolerance = 1;
    bad.counter_checks = bad_counters;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    // Unit mismatch: byte metric declared as count.
    bad_counters[0].tolerance = 0;
    bad_counters[2].unit = "count";
    bad.counter_checks = bad_counters;
    try std.testing.expectError(error.InvalidUnit, validateBaseline(bad));

    // Phase ratio tolerance bounds (multiplier < 1, negative floor, NaN baseline, bad unit).
    bad = base;
    var bad_ratios = try a.dupe(PhaseRatioCheck, base.phase_ratio_checks);
    bad_ratios[0].max_multiplier = 0.5;
    bad.phase_ratio_checks = bad_ratios;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].max_multiplier = 3.0;
    bad_ratios[0].additive_floor = -0.01;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].additive_floor = 0.05;
    bad_ratios[0].baseline = std.math.nan(f64);
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].baseline = 0.07;
    bad_ratios[0].unit = "ms";
    try std.testing.expectError(error.InvalidUnit, validateBaseline(bad));

    // Scaling check small_pages >= large_pages.
    bad = base;
    var bad_scaling = try a.dupe(ScalingCheck, base.scaling_checks);
    bad_scaling[0].small_pages = 500;
    bad_scaling[0].large_pages = 500;
    bad.scaling_checks = bad_scaling;
    try std.testing.expectError(error.InvalidScalingPages, validateBaseline(bad));

    // Vacuous baseline with zero checks must fail.
    bad = base;
    bad.counter_checks = &.{};
    bad.phase_ratio_checks = &.{};
    bad.scaling_checks = &.{};
    try std.testing.expectError(error.EmptyBaselineChecks, validateBaseline(bad));

    // Provenance runs below host_assumptions.min_runs must fail.
    bad = base;
    bad.host_assumptions.min_runs = 20;
    try std.testing.expectError(error.InvalidHostAssumptions, validateBaseline(bad));

    // Check referencing a corpus not in baseline.corpora must fail.
    bad = base;
    const orphan_counters = try a.dupe(CounterCheck, base.counter_checks);
    orphan_counters[0].pages = 999;
    bad.counter_checks = orphan_counters;
    try std.testing.expectError(error.UnknownBaselineCorpusRef, validateBaseline(bad));

    // Duplicate check IDs across phase_ratio_checks and scaling_checks must fail.
    bad = base;
    const dup_scaling = try a.dupe(ScalingCheck, base.scaling_checks);
    dup_scaling[0].id = base.phase_ratio_checks[0].id;
    bad.scaling_checks = dup_scaling;
    try std.testing.expectError(error.DuplicateCheckId, validateBaseline(bad));

    // Invalid statistic / comparator / tolerance_pct bounds.
    bad = base;
    const bad_stat_ratios = try a.dupe(PhaseRatioCheck, base.phase_ratio_checks);
    bad_stat_ratios[0].statistic = "max";
    bad.phase_ratio_checks = bad_stat_ratios;
    try std.testing.expectError(error.InvalidStatistic, validateBaseline(bad));

    bad = base;
    const bad_pct_counters = try a.dupe(CounterCheck, base.counter_checks);
    bad_pct_counters[3].tolerance_pct = 150.0;
    bad.counter_checks = bad_pct_counters;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));
}

test "gate catches corpus drift, wrong mode, counter regressions, phase ratios, and scaling regressions" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);
    const baseline = parsed.value;

    // 1. Forced ratio factor override trips phase ratio checks.
    {
        const report = try makePassingReport(a);
        const verdict = try evaluateGate(a, baseline, report, .{ .ratio_factor_override = 0.0001 });
        try std.testing.expect(!verdict.ok);
        try std.testing.expectEqual(@as(usize, 2), verdict.failed_checks);
    }

    // 2. Forced scaling factor override trips scaling checks.
    {
        const report = try makePassingReport(a);
        const verdict = try evaluateGate(a, baseline, report, .{ .scaling_factor_override = 0.0001 });
        try std.testing.expect(!verdict.ok);
        try std.testing.expectEqual(@as(usize, 1), verdict.failed_checks);
    }

    // 3. Debug mode + corpus digest mismatch fail closed.
    {
        var report = try makePassingReport(a);
        report.environment.optimization = "Debug";
        var bad_corpora = try a.dupe(ReportCorpus, report.corpora);
        bad_corpora[0].sha256 = "0000000000000000000000000000000000000000000000000000000000000000";
        report.corpora = bad_corpora;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(verdict.failed_checks >= 2);
    }

    // 4. Counter regression (extra output read pass + leaf render blowup + quadratic scaling).
    {
        var report = try makePassingReport(a);
        const sums = try a.dupe(ReportSummary, report.summaries);
        for (sums) |*s| {
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "output_reads")) {
                s.max = 2515; // +500 extra output reads
            }
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf") and std.mem.eql(u8, s.metric, "render_ms")) {
                s.median = 25.0; // leaf render regressed to 35% of cold render
            }
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "render_ms")) {
                s.median = 300.0; // 50x scaling from 50p -> 500p
            }
        }
        report.summaries = sums;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(verdict.failed_checks >= 2);
    }

    // 5. Missing required phase fails closed.
    {
        var report = try makePassingReport(a);
        var trimmed: std.ArrayList(ReportSummary) = .empty;
        for (report.summaries) |s| {
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf") and std.mem.eql(u8, s.metric, "dependency_expand_ms")) continue;
            try trimmed.append(a, s);
        }
        report.summaries = trimmed.items;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        const text = try formatVerdict(a, verdict);
        try std.testing.expect(std.mem.indexOf(u8, text, "dependency_expand") != null);
    }

    // 6. Zero denominator, exact-counter min/max drift, and under-sampled runs fail closed.
    {
        var report = try makePassingReport(a);
        report.runs = 5;
        const sums = try a.dupe(ReportSummary, report.summaries);
        for (sums) |*s| {
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "render_ms")) {
                s.median = 0.0;
            }
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "page_reads")) {
                s.min = 499;
                s.max = 500;
            }
        }
        report.summaries = sums;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(verdict.failed_checks >= 3);
    }
}

test "updateBaselineFromReport enforces clean tree, reason, keep-slower, and only-tighten policies" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);
    const baseline = parsed.value;

    // Missing reason rejected.
    const clean_report = try makePassingReport(a);
    try std.testing.expectError(error.MissingUpdateReason, updateBaselineFromReport(a, baseline, clean_report, .{ .reason = "  " }));

    // Conflicting modes rejected.
    try std.testing.expectError(error.ConflictingUpdateModes, updateBaselineFromReport(a, baseline, clean_report, .{
        .reason = "test",
        .keep_slower = true,
        .only_tighten = true,
    }));

    // Dirty tree rejected unless allow_dirty is explicitly set.
    var dirty_report = try makePassingReport(a);
    dirty_report.environment.git_status = " M src/compile.zig";
    try std.testing.expectError(error.DirtyCheckoutReport, updateBaselineFromReport(a, baseline, dirty_report, .{ .reason = "test" }));

    // --keep-slower merges hosts and keeps max across host classes.
    var slower_report = try makePassingReport(a);
    const sums = try a.dupe(ReportSummary, slower_report.summaries);
    for (sums) |*s| {
        if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "proof_pack_ms")) {
            s.median = 10.8; // 0.15 ratio > 0.07 baseline
        }
        if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "output_reads")) {
            s.max = 1800; // faster than 2015 baseline -> keep_slower retains 2015
        }
    }
    slower_report.summaries = sums;
    const merged = try updateBaselineFromReport(a, baseline, slower_report, .{
        .reason = "Merge macOS and ubuntu-latest host classes",
        .keep_slower = true,
    });
    const merged_parsed = try parseBaseline(a, merged.json_bytes);
    try std.testing.expectEqual(@as(usize, 2), merged_parsed.value.provenance.measured_hosts.len);
    try std.testing.expectEqual(@as(u64, 2015), merged_parsed.value.counter_checks[1].baseline);
    try std.testing.expectApproxEqAbs(@as(f64, 0.15), merged_parsed.value.phase_ratio_checks[0].baseline, 0.0001);

    // --only-tighten tightens improved metrics and never loosens slower ones.
    const tightened = try updateBaselineFromReport(a, baseline, slower_report, .{
        .reason = "Tighten output_reads after read-pass unification",
        .only_tighten = true,
    });
    const tightened_parsed = try parseBaseline(a, tightened.json_bytes);
    try std.testing.expectEqual(@as(u64, 1800), tightened_parsed.value.counter_checks[1].baseline);
    try std.testing.expectApproxEqAbs(@as(f64, 0.07), tightened_parsed.value.phase_ratio_checks[0].baseline, 0.0001);

    // Refreshed baseline round-trips cleanly against the report it came from.
    const direct = try updateBaselineFromReport(a, baseline, clean_report, .{
        .reason = "Refresh baseline from clean run",
    });
    const direct_parsed = try parseBaseline(a, direct.json_bytes);
    const verdict = try evaluateGate(a, direct_parsed.value, clean_report, .{});
    try std.testing.expect(verdict.ok);
}

test "checked-in CI baseline parses and satisfies all provenance, unit, and tolerance invariants" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const bytes = @embedFile("baselines/ci-gate-v1.json");
    const parsed = try parseBaseline(arena.allocator(), bytes);
    try std.testing.expectEqualStrings("ci-gate-v1", parsed.value.name);
    try std.testing.expectEqual(@as(usize, 3), parsed.value.corpora.len);
    try std.testing.expectEqual(@as(usize, 4), parsed.value.required_phases.len);
}
