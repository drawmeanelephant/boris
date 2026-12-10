//! Performance regression gate: baseline schema, strict validation, report
//! evaluation, and auditable baseline refresh. Pure std, no external tools.
const std = @import("std");

pub const baseline_format = "boris-benchmark-baseline";
pub const baseline_schema_version: u32 = 2;
pub const supported_corpus_version: u32 = 2;
pub const supported_report_schema_version: u32 = 2;
pub const gate_result_format = "boris-benchmark-gate-result";
pub const gate_result_schema_version: u32 = 2;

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
    zig_version_policy: []const u8,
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
    pairing: []const u8,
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
    pairing: []const u8,
    statistic: []const u8,
    unit: []const u8,
    baseline: f64,
    max_multiplier: f64,
    additive_floor: f64 = 0.0,
};

pub const RatioOverride = struct {
    id: []const u8,
    baseline: f64,
    max_multiplier: f64,
    additive_floor: f64 = 0.0,
};

pub const RunnerProfile = struct {
    id: []const u8,
    os_contains: []const []const u8 = &.{},
    cpu_contains: []const []const u8 = &.{},
    phase_ratio_overrides: []const RatioOverride = &.{},
    scaling_overrides: []const RatioOverride = &.{},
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
    runner_profiles: []const RunnerProfile = &.{},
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

pub const ReportSample = struct {
    profile: []const u8,
    pages: usize,
    iteration: usize,
    warmup: bool,
    scenario: []const u8,
    wall_ms: f64,
    timings_total_ms: ?f64 = null,
    scan_ms: ?f64 = null,
    parse_ms: ?f64 = null,
    graph_validate_ms: ?f64 = null,
    dependency_resolve_ms: ?f64 = null,
    fingerprint_ms: ?f64 = null,
    dependency_expand_ms: ?f64 = null,
    render_ms: ?f64 = null,
    heading_harvest_ms: ?f64 = null,
    search_ms: ?f64 = null,
    link_audit_ms: ?f64 = null,
    inventory_ms: ?f64 = null,
    stage_commit_ms: ?f64 = null,
    evidence_state_ms: ?f64 = null,
    checks_ms: ?f64 = null,
    claims_ms: ?f64 = null,
    touches_ms: ?f64 = null,
    proof_pack_ms: ?f64 = null,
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
    samples: []const ReportSample,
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
    allow_loosen: bool = false,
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
    baseline_zig_version: []const u8,
    runner_profile: []const u8 = "default",
    report_commit: []const u8,
    report_zig_version: []const u8,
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
    "stage_commit",
    "evidence_state",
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
    "stage_commit_ms",
    "evidence_state_ms",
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
    "staged_page_writes",
    "unchanged_page_reuses",
    "stage_renames",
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
    if (zigMajorMinor(p.zig_version) == null) return error.InvalidProvenance;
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
    if (isBlank(ha.zig_version_policy)) return error.InvalidHostAssumptions;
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
        if (!std.mem.eql(u8, rc.pairing, "per_iteration")) return error.InvalidPairing;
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
        if (!std.mem.eql(u8, sc.pairing, "unpaired_summary") and !std.mem.eql(u8, sc.pairing, "per_iteration")) {
            return error.InvalidPairing;
        }
        if (!isValidStatistic(sc.statistic)) return error.InvalidStatistic;
        if (!std.mem.eql(u8, sc.unit, "ratio")) return error.InvalidUnit;
        if (!isValidRatioTolerance(sc.baseline, sc.max_multiplier, sc.additive_floor)) return error.InvalidTolerance;
    }

    for (b.runner_profiles, 0..) |rp, i| {
        if (isBlank(rp.id) or std.mem.eql(u8, rp.id, "default") or std.mem.eql(u8, rp.id, "ambiguous")) {
            return error.InvalidRunnerProfile;
        }
        for (b.runner_profiles[0..i]) |prev| {
            if (std.mem.eql(u8, prev.id, rp.id)) return error.DuplicateRunnerProfile;
        }
        if (rp.os_contains.len == 0 and rp.cpu_contains.len == 0) return error.InvalidRunnerProfile;
        for (rp.os_contains) |tok| {
            if (isBlank(tok)) return error.InvalidRunnerProfile;
        }
        for (rp.cpu_contains) |tok| {
            if (isBlank(tok)) return error.InvalidRunnerProfile;
        }
        if (rp.phase_ratio_overrides.len == 0 and rp.scaling_overrides.len == 0) return error.InvalidRunnerProfile;
        for (rp.phase_ratio_overrides, 0..) |ov, j| {
            if (isBlank(ov.id)) return error.InvalidCheckId;
            if (!hasPhaseRatioCheck(b.phase_ratio_checks, ov.id)) return error.UnknownRunnerOverrideCheckId;
            for (rp.phase_ratio_overrides[0..j]) |prev| {
                if (std.mem.eql(u8, prev.id, ov.id)) return error.DuplicateCheckId;
            }
            if (!isValidRatioTolerance(ov.baseline, ov.max_multiplier, ov.additive_floor)) return error.InvalidTolerance;
        }
        for (rp.scaling_overrides, 0..) |ov, j| {
            if (isBlank(ov.id)) return error.InvalidCheckId;
            if (!hasScalingCheck(b.scaling_checks, ov.id)) return error.UnknownRunnerOverrideCheckId;
            for (rp.scaling_overrides[0..j]) |prev| {
                if (std.mem.eql(u8, prev.id, ov.id)) return error.DuplicateCheckId;
            }
            if (!isValidRatioTolerance(ov.baseline, ov.max_multiplier, ov.additive_floor)) return error.InvalidTolerance;
        }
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
    {
        const base_mm = zigMajorMinor(baseline.provenance.zig_version) orelse "";
        const rep_mm = zigMajorMinor(report.environment.zig);
        const zig_ok = rep_mm != null and std.mem.eql(u8, rep_mm.?, base_mm);
        const zig_detail = if (!zig_ok)
            try std.fmt.allocPrint(a, "zig={s} (incompatible with baseline minor series {s}.x, baseline={s})", .{ report.environment.zig, base_mm, baseline.provenance.zig_version })
        else if (std.mem.eql(u8, report.environment.zig, baseline.provenance.zig_version))
            try std.fmt.allocPrint(a, "zig={s} matches baseline {s}", .{ report.environment.zig, baseline.provenance.zig_version })
        else
            try std.fmt.allocPrint(a, "zig={s} matches baseline minor series {s}.x (baseline={s}; patch drift allowed per zig_version_policy)", .{ report.environment.zig, base_mm, baseline.provenance.zig_version });
        try recordBoolCheck(a, &checks, &failures, "precondition", "zig-minor-series", zig_ok, "version", null, null, zig_detail);
    }

    const runner_match = resolveRunnerProfile(baseline.runner_profiles, report.environment);
    var active_profile: ?*const RunnerProfile = null;
    var runner_profile_id: []const u8 = "default";
    switch (runner_match) {
        .default => {},
        .matched => |idx| {
            active_profile = &baseline.runner_profiles[idx];
            runner_profile_id = baseline.runner_profiles[idx].id;
        },
        .ambiguous => |pair| {
            runner_profile_id = "ambiguous";
            const detail = try std.fmt.allocPrint(
                a,
                "ambiguous runner_profiles match ({s} and {s}) for os={s}, cpu={s}",
                .{ pair.first, pair.second, report.environment.os, report.environment.cpu },
            );
            try recordBoolCheck(a, &checks, &failures, "precondition", "runner-profile-match", false, "profile", null, null, detail);
        },
    }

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

    // 5. Within-run paired dimensionless phase ratios (computed per iteration first).
    for (baseline.phase_ratio_checks) |rc| {
        const override = if (active_profile) |prof| findRatioOverride(prof.phase_ratio_overrides, rc.id) else null;
        const eff_baseline = if (override) |ov| ov.baseline else rc.baseline;
        const eff_mult = if (override) |ov| ov.max_multiplier else rc.max_multiplier;
        const eff_floor = if (override) |ov| ov.additive_floor else rc.additive_floor;
        const stats = computePhaseRatio(a, report.samples, report.runs, rc) catch |err| {
            const detail = try formatRatioComputeError(
                a,
                err,
                "{s}.{s} / {s}.{s} ({s}:{d}, pairing={s})",
                .{ rc.numerator_scenario, rc.numerator_metric, rc.denominator_scenario, rc.denominator_metric, rc.profile, rc.pages, rc.pairing },
            );
            try checks.append(a, .{ .kind = "phase_ratio", .id = rc.id, .ok = false, .unit = rc.unit, .baseline = eff_baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[phase_ratio] {s}: {s}", .{ rc.id, detail }));
            continue;
        };
        const measured = stats.value;
        const limit = ratioLimit(eff_baseline, eff_mult, eff_floor, opts.ratio_factor_override);
        const ok = measured <= limit;
        const cmp = if (ok) "<=" else ">";
        const detail = if (override != null)
            try std.fmt.allocPrint(
                a,
                "paired({s}, n={d}) {s}={d:.4} [min={d:.4}..max={d:.4}] {s} limit={d:.4} (baseline={d:.4}, mult={d:.2}x, floor={d:.4}, profile={s})",
                .{ rc.pairing, stats.n, rc.statistic, measured, stats.min, stats.max, cmp, limit, eff_baseline, eff_mult, eff_floor, runner_profile_id },
            )
        else
            try std.fmt.allocPrint(
                a,
                "paired({s}, n={d}) {s}={d:.4} [min={d:.4}..max={d:.4}] {s} limit={d:.4} (baseline={d:.4}, mult={d:.2}x, floor={d:.4})",
                .{ rc.pairing, stats.n, rc.statistic, measured, stats.min, stats.max, cmp, limit, eff_baseline, eff_mult, eff_floor },
            );
        try checks.append(a, .{
            .kind = "phase_ratio",
            .id = rc.id,
            .ok = ok,
            .unit = rc.unit,
            .measured = measured,
            .baseline = eff_baseline,
            .limit = limit,
            .detail = detail,
        });
        if (!ok) try failures.append(a, try std.fmt.allocPrint(a, "[phase_ratio] {s}: {s}", .{ rc.id, detail }));
    }

    // 6. Multi-size corpus scaling ratios (pairing declared explicitly per check).
    for (baseline.scaling_checks) |sc| {
        const override = if (active_profile) |prof| findRatioOverride(prof.scaling_overrides, sc.id) else null;
        const eff_baseline = if (override) |ov| ov.baseline else sc.baseline;
        const eff_mult = if (override) |ov| ov.max_multiplier else sc.max_multiplier;
        const eff_floor = if (override) |ov| ov.additive_floor else sc.additive_floor;
        const stats = computeScalingRatio(a, report.samples, report.runs, sc) catch |err| {
            const detail = try formatRatioComputeError(
                a,
                err,
                "{s} {s} ({s}:{d} -> {d}, pairing={s})",
                .{ sc.scenario, sc.metric, sc.profile, sc.small_pages, sc.large_pages, sc.pairing },
            );
            try checks.append(a, .{ .kind = "scaling", .id = sc.id, .ok = false, .unit = sc.unit, .baseline = eff_baseline, .detail = detail });
            try failures.append(a, try std.fmt.allocPrint(a, "[scaling] {s}: {s}", .{ sc.id, detail }));
            continue;
        };
        const measured = stats.value;
        const limit = ratioLimit(eff_baseline, eff_mult, eff_floor, opts.scaling_factor_override);
        const ok = measured <= limit;
        const cmp = if (ok) "<=" else ">";
        const detail = if (std.mem.eql(u8, sc.pairing, "unpaired_summary")) blk: {
            if (override != null) {
                break :blk try std.fmt.allocPrint(
                    a,
                    "unpaired_summary(n={d}/{d}) {s}={d:.2}x ({d:.3}ms @ {d}p / {d:.3}ms @ {d}p) {s} limit={d:.2}x (baseline={d:.2}x, mult={d:.2}x, floor={d:.2}x, profile={s})",
                    .{ stats.n, stats.den_n, sc.statistic, measured, stats.large_stat, sc.large_pages, stats.small_stat, sc.small_pages, cmp, limit, eff_baseline, eff_mult, eff_floor, runner_profile_id },
                );
            }
            break :blk try std.fmt.allocPrint(
                a,
                "unpaired_summary(n={d}/{d}) {s}={d:.2}x ({d:.3}ms @ {d}p / {d:.3}ms @ {d}p) {s} limit={d:.2}x (baseline={d:.2}x, mult={d:.2}x, floor={d:.2}x)",
                .{ stats.n, stats.den_n, sc.statistic, measured, stats.large_stat, sc.large_pages, stats.small_stat, sc.small_pages, cmp, limit, eff_baseline, eff_mult, eff_floor },
            );
        } else blk: {
            if (override != null) {
                break :blk try std.fmt.allocPrint(
                    a,
                    "paired({s}, n={d}) {s}={d:.2}x [min={d:.2}x..max={d:.2}x] {s} limit={d:.2}x (baseline={d:.2}x, mult={d:.2}x, floor={d:.2}x, profile={s})",
                    .{ sc.pairing, stats.n, sc.statistic, measured, stats.min, stats.max, cmp, limit, eff_baseline, eff_mult, eff_floor, runner_profile_id },
                );
            }
            break :blk try std.fmt.allocPrint(
                a,
                "paired({s}, n={d}) {s}={d:.2}x [min={d:.2}x..max={d:.2}x] {s} limit={d:.2}x (baseline={d:.2}x, mult={d:.2}x, floor={d:.2}x)",
                .{ sc.pairing, stats.n, sc.statistic, measured, stats.min, stats.max, cmp, limit, eff_baseline, eff_mult, eff_floor },
            );
        };
        try checks.append(a, .{
            .kind = "scaling",
            .id = sc.id,
            .ok = ok,
            .unit = sc.unit,
            .measured = measured,
            .baseline = eff_baseline,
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
        .baseline_zig_version = baseline.provenance.zig_version,
        .runner_profile = runner_profile_id,
        .report_commit = report.environment.commit,
        .report_zig_version = report.environment.zig,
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
    try appendFmt(a, &buf, "benchmark-gate: baseline={s} (commit={s}, zig={s}, runner_profile={s}) vs report (commit={s}, zig={s}, mode={s}, runs={d}, warmup={d})\n", .{
        v.baseline_name,
        shortToken(v.baseline_commit, 12),
        v.baseline_zig_version,
        v.runner_profile,
        shortToken(v.report_commit, 12),
        v.report_zig_version,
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
    const mode_count: u8 = @as(u8, @intFromBool(opts.keep_slower)) +
        @as(u8, @intFromBool(opts.only_tighten)) +
        @as(u8, @intFromBool(opts.allow_loosen));
    if (mode_count > 1) return error.ConflictingUpdateModes;
    if (report.schema_version != supported_report_schema_version) return error.UnsupportedReportSchema;
    if (report.corpus_version != supported_corpus_version) return error.UnsupportedCorpusVersion;
    if (!std.mem.eql(u8, report.environment.optimization, "ReleaseFast")) return error.NonReleaseFastReport;
    if (report.environment.jobs != existing.host_assumptions.jobs) return error.MismatchedJobs;
    if (report.runs < existing.host_assumptions.min_runs or report.warmup < existing.host_assumptions.min_warmup) {
        return error.UnderSampledReport;
    }
    if (zigMajorMinor(report.environment.zig) == null) return error.InvalidReportZigVersion;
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

    // Update measured_hosts list (normalize blank CPU from legacy Linux reports).
    const report_cpu = if (isBlank(report.environment.cpu)) "unspecified" else report.environment.cpu;
    const report_host: HostInfo = .{
        .os = report.environment.os,
        .cpu = report_cpu,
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

    const runner_match = resolveRunnerProfile(existing.runner_profiles, report.environment);
    const matched_profile_idx: ?usize = switch (runner_match) {
        .default => null,
        .matched => |idx| idx,
        .ambiguous => return error.AmbiguousRunnerProfile,
    };
    var new_profiles = try a.alloc(RunnerProfile, existing.runner_profiles.len);
    for (existing.runner_profiles, 0..) |rp, i| {
        new_profiles[i] = rp;
        new_profiles[i].phase_ratio_overrides = try a.dupe(RatioOverride, rp.phase_ratio_overrides);
        new_profiles[i].scaling_overrides = try a.dupe(RatioOverride, rp.scaling_overrides);
    }

    var loosened_count: usize = 0;

    // Update counter checks.
    var new_counters = try a.alloc(CounterCheck, existing.counter_checks.len);
    for (existing.counter_checks, 0..) |c, i| {
        const s = findSummary(report.summaries, c.profile, c.pages, c.scenario, c.metric) orelse return error.MissingMetricInReport;
        if (s.n < report.runs) return error.UnderSampledReport;
        if (s.max < 0.0 or !std.math.isFinite(s.max)) return error.InvalidMeasuredValue;
        const measured: u64 = @intFromFloat(@round(s.max));
        const would_loosen = if (std.mem.eql(u8, c.comparator, "exact"))
            measured != c.baseline
        else
            measured > c.baseline;
        if (would_loosen and !opts.keep_slower and !opts.only_tighten and !opts.allow_loosen) {
            loosened_count += 1;
        }
        const next_val: u64 = if (opts.keep_slower)
            @max(c.baseline, measured)
        else if (opts.only_tighten)
            if (std.mem.eql(u8, c.comparator, "exact")) c.baseline else @min(c.baseline, measured)
        else
            measured;
        new_counters[i] = c;
        new_counters[i].baseline = next_val;
        if (next_val != c.baseline) {
            try appendFmt(a, &diff, "  counter {s}:{d} {s}.{s}: {d} -> {d} ({s})\n", .{ c.profile, c.pages, c.scenario, c.metric, c.baseline, next_val, c.unit });
        }
    }

    // Update phase ratio checks using the exact same paired per-iteration math as evaluateGate.
    var new_ratios = try a.alloc(PhaseRatioCheck, existing.phase_ratio_checks.len);
    for (existing.phase_ratio_checks, 0..) |rc, i| {
        const stats = computePhaseRatio(a, report.samples, report.runs, rc) catch |err| return mapRatioComputeError(err);
        const measured = roundRatio(stats.value);
        new_ratios[i] = rc;
        if (matched_profile_idx) |pidx| {
            if (findRatioOverrideMut(@constCast(new_profiles[pidx].phase_ratio_overrides), rc.id)) |ov| {
                const ov_rounded = roundRatio(ov.baseline);
                if (measured > ov_rounded and !opts.keep_slower and !opts.only_tighten and !opts.allow_loosen) {
                    loosened_count += 1;
                }
                const next_ov = selectRatioUpdate(ov.baseline, measured, opts);
                if (next_ov != ov.baseline) {
                    try appendFmt(a, &diff, "  phase_ratio [profile:{s}] {s}: {d:.4} -> {d:.4}\n", .{ new_profiles[pidx].id, rc.id, ov.baseline, next_ov });
                    ov.baseline = next_ov;
                }
                if (opts.keep_slower and measured > rc.baseline) {
                    new_ratios[i].baseline = measured;
                    try appendFmt(a, &diff, "  phase_ratio {s}: {d:.4} -> {d:.4}\n", .{ rc.id, rc.baseline, measured });
                }
                continue;
            }
        }
        const existing_rounded = roundRatio(rc.baseline);
        if (measured > existing_rounded and !opts.keep_slower and !opts.only_tighten and !opts.allow_loosen) {
            loosened_count += 1;
        }
        const next_val = selectRatioUpdate(rc.baseline, measured, opts);
        new_ratios[i].baseline = next_val;
        if (next_val != rc.baseline) {
            try appendFmt(a, &diff, "  phase_ratio {s}: {d:.4} -> {d:.4}\n", .{ rc.id, rc.baseline, next_val });
        }
    }

    // Update scaling checks using the exact same pairing math as evaluateGate.
    var new_scaling = try a.alloc(ScalingCheck, existing.scaling_checks.len);
    for (existing.scaling_checks, 0..) |sc, i| {
        const stats = computeScalingRatio(a, report.samples, report.runs, sc) catch |err| return mapRatioComputeError(err);
        const measured = roundRatio(stats.value);
        new_scaling[i] = sc;
        if (matched_profile_idx) |pidx| {
            if (findRatioOverrideMut(@constCast(new_profiles[pidx].scaling_overrides), sc.id)) |ov| {
                const ov_rounded = roundRatio(ov.baseline);
                if (measured > ov_rounded and !opts.keep_slower and !opts.only_tighten and !opts.allow_loosen) {
                    loosened_count += 1;
                }
                const next_ov = selectRatioUpdate(ov.baseline, measured, opts);
                if (next_ov != ov.baseline) {
                    try appendFmt(a, &diff, "  scaling [profile:{s}] {s}: {d:.4} -> {d:.4}\n", .{ new_profiles[pidx].id, sc.id, ov.baseline, next_ov });
                    ov.baseline = next_ov;
                }
                if (opts.keep_slower and measured > sc.baseline) {
                    new_scaling[i].baseline = measured;
                    try appendFmt(a, &diff, "  scaling {s}: {d:.4} -> {d:.4}\n", .{ sc.id, sc.baseline, measured });
                }
                continue;
            }
        }
        const existing_rounded = roundRatio(sc.baseline);
        if (measured > existing_rounded and !opts.keep_slower and !opts.only_tighten and !opts.allow_loosen) {
            loosened_count += 1;
        }
        const next_val = selectRatioUpdate(sc.baseline, measured, opts);
        new_scaling[i].baseline = next_val;
        if (next_val != sc.baseline) {
            try appendFmt(a, &diff, "  scaling {s}: {d:.4} -> {d:.4}\n", .{ sc.id, sc.baseline, next_val });
        }
    }

    if (loosened_count > 0) return error.BaselineLooseningRequiresOptIn;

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
        .runner_profiles = new_profiles,
    };
    try validateBaseline(updated);

    const raw_json = try std.json.Stringify.valueAlloc(a, updated, .{ .whitespace = .indent_2 });
    const with_newline = try std.fmt.allocPrint(a, "{s}\n", .{raw_json});
    return .{
        .json_bytes = with_newline,
        .diff_text = try diff.toOwnedSlice(a),
    };
}

const RatioComputeError = error{
    OutOfMemory,
    DuplicateIteration,
    UnmatchedIteration,
    InsufficientSamples,
    InvalidNumerator,
    NonPositiveDenominator,
};

const PhaseRatioStats = struct {
    value: f64,
    min: f64,
    median: f64,
    max: f64,
    n: usize,
};

const ScalingRatioStats = struct {
    value: f64,
    min: f64 = 0.0,
    max: f64 = 0.0,
    small_stat: f64 = 0.0,
    large_stat: f64 = 0.0,
    n: usize,
    den_n: usize,
};

const IterMetric = struct {
    iteration: usize,
    value: f64,
};

fn collectIterMetrics(
    a: std.mem.Allocator,
    samples: []const ReportSample,
    profile: []const u8,
    pages: usize,
    scenario: []const u8,
    metric: []const u8,
) RatioComputeError![]IterMetric {
    var out: std.ArrayList(IterMetric) = .empty;
    for (samples) |s| {
        if (s.warmup) continue;
        if (s.pages != pages or !std.mem.eql(u8, s.profile, profile) or !std.mem.eql(u8, s.scenario, scenario)) continue;
        for (out.items) |prev| {
            if (prev.iteration == s.iteration) return error.DuplicateIteration;
        }
        const val = sampleTimingMetric(s, metric) orelse return error.InsufficientSamples;
        try out.append(a, .{ .iteration = s.iteration, .value = val });
    }
    return out.toOwnedSlice(a);
}

fn computePairedRatios(
    a: std.mem.Allocator,
    num_items: []const IterMetric,
    den_items: []const IterMetric,
    min_runs: usize,
    statistic: []const u8,
) RatioComputeError!PhaseRatioStats {
    if (num_items.len == 0 or den_items.len == 0) return error.InsufficientSamples;
    if (num_items.len != den_items.len) return error.UnmatchedIteration;
    var ratios: std.ArrayList(f64) = .empty;
    for (num_items) |num| {
        var found_den: ?f64 = null;
        for (den_items) |den| {
            if (den.iteration == num.iteration) {
                found_den = den.value;
                break;
            }
        }
        const den_val = found_den orelse return error.UnmatchedIteration;
        if (!std.math.isFinite(num.value) or num.value < 0.0) return error.InvalidNumerator;
        if (!std.math.isFinite(den_val) or den_val <= 0.0) return error.NonPositiveDenominator;
        try ratios.append(a, num.value / den_val);
    }
    if (ratios.items.len < min_runs or ratios.items.len == 0) return error.InsufficientSamples;
    std.mem.sort(f64, ratios.items, {}, std.sort.asc(f64));
    const n = ratios.items.len;
    const med = sortedMedian(ratios.items);
    const val = if (std.mem.eql(u8, statistic, "min")) ratios.items[0] else med;
    return .{
        .value = val,
        .min = ratios.items[0],
        .median = med,
        .max = ratios.items[n - 1],
        .n = n,
    };
}

fn computePhaseRatio(
    a: std.mem.Allocator,
    samples: []const ReportSample,
    min_runs: usize,
    rc: PhaseRatioCheck,
) RatioComputeError!PhaseRatioStats {
    const num_items = try collectIterMetrics(a, samples, rc.profile, rc.pages, rc.numerator_scenario, rc.numerator_metric);
    const den_items = try collectIterMetrics(a, samples, rc.profile, rc.pages, rc.denominator_scenario, rc.denominator_metric);
    return computePairedRatios(a, num_items, den_items, min_runs, rc.statistic);
}

fn computeScalingRatio(
    a: std.mem.Allocator,
    samples: []const ReportSample,
    min_runs: usize,
    sc: ScalingCheck,
) RatioComputeError!ScalingRatioStats {
    const small_items = try collectIterMetrics(a, samples, sc.profile, sc.small_pages, sc.scenario, sc.metric);
    const large_items = try collectIterMetrics(a, samples, sc.profile, sc.large_pages, sc.scenario, sc.metric);
    if (std.mem.eql(u8, sc.pairing, "per_iteration")) {
        const paired = try computePairedRatios(a, large_items, small_items, min_runs, sc.statistic);
        return .{
            .value = paired.value,
            .min = paired.min,
            .max = paired.max,
            .n = paired.n,
            .den_n = paired.n,
        };
    }
    if (small_items.len < min_runs or large_items.len < min_runs or small_items.len == 0 or large_items.len == 0) {
        return error.InsufficientSamples;
    }
    var small_vals = try a.alloc(f64, small_items.len);
    for (small_items, 0..) |item, i| {
        if (!std.math.isFinite(item.value) or item.value <= 0.0) return error.NonPositiveDenominator;
        small_vals[i] = item.value;
    }
    var large_vals = try a.alloc(f64, large_items.len);
    for (large_items, 0..) |item, i| {
        if (!std.math.isFinite(item.value) or item.value < 0.0) return error.InvalidNumerator;
        large_vals[i] = item.value;
    }
    std.mem.sort(f64, small_vals, {}, std.sort.asc(f64));
    std.mem.sort(f64, large_vals, {}, std.sort.asc(f64));
    const small_stat = sortedStat(small_vals, sc.statistic);
    const large_stat = sortedStat(large_vals, sc.statistic);
    if (small_stat <= 0.0) return error.NonPositiveDenominator;
    return .{
        .value = large_stat / small_stat,
        .small_stat = small_stat,
        .large_stat = large_stat,
        .n = large_vals.len,
        .den_n = small_vals.len,
    };
}

fn formatRatioComputeError(a: std.mem.Allocator, err: RatioComputeError, comptime target_fmt: []const u8, args: anytype) ![]const u8 {
    const target = try std.fmt.allocPrint(a, target_fmt, args);
    return switch (err) {
        error.DuplicateIteration => std.fmt.allocPrint(a, "duplicate non-warmup iteration for {s}", .{target}),
        error.UnmatchedIteration => std.fmt.allocPrint(a, "unmatched non-warmup iteration set for {s}", .{target}),
        error.InsufficientSamples => std.fmt.allocPrint(a, "insufficient raw non-warmup samples for {s}", .{target}),
        error.InvalidNumerator => std.fmt.allocPrint(a, "invalid negative or non-finite numerator sample for {s}", .{target}),
        error.NonPositiveDenominator => std.fmt.allocPrint(a, "non-positive or non-finite denominator sample for {s}", .{target}),
        error.OutOfMemory => error.OutOfMemory,
    };
}

fn mapRatioComputeError(err: RatioComputeError) error{
    OutOfMemory,
    UnderSampledReport,
    InvalidMeasuredValue,
} {
    return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InsufficientSamples => error.UnderSampledReport,
        error.DuplicateIteration, error.UnmatchedIteration, error.InvalidNumerator, error.NonPositiveDenominator => error.InvalidMeasuredValue,
    };
}

fn sortedMedian(sorted: []const f64) f64 {
    const n = sorted.len;
    return if (n % 2 == 0) (sorted[n / 2 - 1] + sorted[n / 2]) / 2.0 else sorted[n / 2];
}

fn sortedStat(sorted: []const f64, statistic: []const u8) f64 {
    if (std.mem.eql(u8, statistic, "min")) return sorted[0];
    return sortedMedian(sorted);
}

fn sampleTimingMetric(s: ReportSample, metric: []const u8) ?f64 {
    if (std.mem.eql(u8, metric, "wall_ms")) return s.wall_ms;
    if (std.mem.eql(u8, metric, "timings_total_ms")) return s.timings_total_ms;
    if (std.mem.eql(u8, metric, "scan_ms")) return s.scan_ms;
    if (std.mem.eql(u8, metric, "parse_ms")) return s.parse_ms;
    if (std.mem.eql(u8, metric, "graph_validate_ms")) return s.graph_validate_ms;
    if (std.mem.eql(u8, metric, "dependency_resolve_ms")) return s.dependency_resolve_ms;
    if (std.mem.eql(u8, metric, "fingerprint_ms")) return s.fingerprint_ms;
    if (std.mem.eql(u8, metric, "dependency_expand_ms")) return s.dependency_expand_ms;
    if (std.mem.eql(u8, metric, "render_ms")) return s.render_ms;
    if (std.mem.eql(u8, metric, "heading_harvest_ms")) return s.heading_harvest_ms;
    if (std.mem.eql(u8, metric, "search_ms")) return s.search_ms;
    if (std.mem.eql(u8, metric, "link_audit_ms")) return s.link_audit_ms;
    if (std.mem.eql(u8, metric, "inventory_ms")) return s.inventory_ms;
    if (std.mem.eql(u8, metric, "stage_commit_ms")) return s.stage_commit_ms;
    if (std.mem.eql(u8, metric, "evidence_state_ms")) return s.evidence_state_ms;
    if (std.mem.eql(u8, metric, "checks_ms")) return s.checks_ms;
    if (std.mem.eql(u8, metric, "claims_ms")) return s.claims_ms;
    if (std.mem.eql(u8, metric, "touches_ms")) return s.touches_ms;
    if (std.mem.eql(u8, metric, "proof_pack_ms")) return s.proof_pack_ms;
    return null;
}

fn zigMajorMinor(version: []const u8) ?[]const u8 {
    const trimmed = std.mem.trim(u8, version, " \t\r\n");
    const first_dot = std.mem.indexOfScalar(u8, trimmed, '.') orelse return null;
    if (first_dot == 0 or !allAsciiDigits(trimmed[0..first_dot])) return null;
    const after_first = trimmed[first_dot + 1 ..];
    const second_dot_rel = std.mem.indexOfScalar(u8, after_first, '.') orelse return null;
    if (second_dot_rel == 0 or !allAsciiDigits(after_first[0..second_dot_rel])) return null;
    const patch_start = first_dot + 1 + second_dot_rel + 1;
    if (patch_start >= trimmed.len) return null;
    if (trimmed[patch_start] < '0' or trimmed[patch_start] > '9') return null;
    return trimmed[0 .. first_dot + 1 + second_dot_rel];
}

fn allAsciiDigits(s: []const u8) bool {
    if (s.len == 0) return false;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return false;
    }
    return true;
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

fn selectRatioUpdate(existing: f64, measured: f64, opts: UpdateOptions) f64 {
    if (opts.keep_slower) return @max(existing, measured);
    if (opts.only_tighten) return @min(existing, measured);
    return measured;
}

const RunnerMatch = union(enum) {
    default,
    matched: usize,
    ambiguous: struct { first: []const u8, second: []const u8 },
};

fn containsAsciiIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (needle.len > haystack.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

fn matchesRunnerProfile(rp: RunnerProfile, env: ReportEnvironment) bool {
    for (rp.os_contains) |tok| {
        if (!containsAsciiIgnoreCase(env.os, tok)) return false;
    }
    for (rp.cpu_contains) |tok| {
        if (!containsAsciiIgnoreCase(env.cpu, tok)) return false;
    }
    return true;
}

fn resolveRunnerProfile(profiles: []const RunnerProfile, env: ReportEnvironment) RunnerMatch {
    var matched_idx: ?usize = null;
    for (profiles, 0..) |rp, i| {
        if (matchesRunnerProfile(rp, env)) {
            if (matched_idx) |prev| {
                return .{ .ambiguous = .{ .first = profiles[prev].id, .second = rp.id } };
            }
            matched_idx = i;
        }
    }
    return if (matched_idx) |idx| .{ .matched = idx } else .default;
}

fn findRatioOverride(overrides: []const RatioOverride, id: []const u8) ?RatioOverride {
    for (overrides) |ov| {
        if (std.mem.eql(u8, ov.id, id)) return ov;
    }
    return null;
}

fn findRatioOverrideMut(overrides: []RatioOverride, id: []const u8) ?*RatioOverride {
    for (overrides) |*ov| {
        if (std.mem.eql(u8, ov.id, id)) return ov;
    }
    return null;
}

fn hasPhaseRatioCheck(checks: []const PhaseRatioCheck, id: []const u8) bool {
    for (checks) |c| {
        if (std.mem.eql(u8, c.id, id)) return true;
    }
    return false;
}

fn hasScalingCheck(checks: []const ScalingCheck, id: []const u8) bool {
    for (checks) |c| {
        if (std.mem.eql(u8, c.id, id)) return true;
    }
    return false;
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
    \\  "schema_version": 2,
    \\  "name": "test-gate-v2",
    \\  "provenance": {
    \\    "updated_at_utc": "2026-12-09T01:00:00Z",
    \\    "commit": "3bf1574bff8d3bd47af28bf91f1605deca44eddc",
    \\    "boris_version": "boris/2026.12.1",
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
    \\    "zig_version_policy": "Require matching Zig major.minor series (0.17.x); allow patch drift (e.g. CI 0.17.0 vs local 0.17.1).",
    \\    "watch_excluded_reason": "watch-edit excluded due to polling jitter and no --timings output",
    \\    "wall_time_policy": "No absolute host wall-time assertions; gate uses counters, per-iteration paired phase ratios, and unpaired_summary scaling ratios."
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
    \\      "pairing": "per_iteration",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 0.0700,
    \\      "max_multiplier": 1.6,
    \\      "additive_floor": 0.0200
    \\    },
    \\    {
    \\      "id": "parent-500-leaf-render-vs-cold-render",
    \\      "profile": "parent",
    \\      "pages": 500,
    \\      "numerator_scenario": "incremental-leaf",
    \\      "numerator_metric": "render_ms",
    \\      "denominator_scenario": "cold",
    \\      "denominator_metric": "render_ms",
    \\      "pairing": "per_iteration",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 0.0060,
    \\      "max_multiplier": 2.0,
    \\      "additive_floor": 0.0100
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
    \\      "pairing": "unpaired_summary",
    \\      "statistic": "median",
    \\      "unit": "ratio",
    \\      "baseline": 12.0,
    \\      "max_multiplier": 1.6,
    \\      "additive_floor": 2.0
    \\    }
    \\  ]
    \\}
;

fn makePassingSamples(a: std.mem.Allocator) ![]ReportSample {
    var list: std.ArrayList(ReportSample) = .empty;
    // Include warmup samples with extreme values to ensure warmup is always ignored.
    for (0..2) |it| {
        try list.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = true,
            .scenario = "cold",
            .wall_ms = 500.0,
            .parse_ms = 100.0,
            .render_ms = 0.001,
            .proof_pack_ms = 100.0,
        });
        try list.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = true,
            .scenario = "cold",
            .wall_ms = 5000.0,
            .parse_ms = 500.0,
            .render_ms = 0.001,
            .proof_pack_ms = 500.0,
        });
        try list.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = true,
            .scenario = "incremental-leaf",
            .wall_ms = 5000.0,
            .fingerprint_ms = 500.0,
            .dependency_expand_ms = 500.0,
            .render_ms = 500.0,
        });
    }
    for (2..12) |it| {
        try list.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 10.0,
            .parse_ms = 1.0,
            .render_ms = 6.0,
            .proof_pack_ms = 1.0,
        });
        try list.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 5.0,
            .fingerprint_ms = 1.4,
            .dependency_expand_ms = 0.01,
            .render_ms = 0.25,
        });
        try list.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 100.0,
            .parse_ms = 12.0,
            .render_ms = 72.0,
            .proof_pack_ms = 5.0,
        });
        try list.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 40.0,
            .fingerprint_ms = 18.0,
            .dependency_expand_ms = 0.05,
            .render_ms = 0.4,
        });
    }
    return list.toOwnedSlice(a);
}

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
        .boris_version = "boris/2026.12.1",
        .binary_sha256 = sample_bin_sha,
        .corpus_version = 2,
        .corpora = try a.dupe(ReportCorpus, &.{
            .{ .profile = "parent", .pages = 50, .sha256 = sample_sha_50 },
            .{ .profile = "parent", .pages = 500, .sha256 = sample_sha_500 },
        }),
        .runs = 10,
        .warmup = 2,
        .samples = try makePassingSamples(a),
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

test "baseline validation rejects malformed provenance, host assumptions, pairing, units, and tolerances" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    // Unknown top-level field must fail closed.
    const unknown_field = try std.mem.replaceOwned(u8, a, valid_baseline_json, "\"name\": \"test-gate-v2\",", "\"name\": \"test-gate-v2\", \"bogus\": 1,");
    try std.testing.expectError(error.InvalidBaselineJson, parseBaseline(a, unknown_field));

    const parsed = try parseBaseline(a, valid_baseline_json);
    const base = parsed.value;

    // Bad format / schema (including retired v1 schema).
    var bad = base;
    bad.format = "wrong";
    try std.testing.expectError(error.InvalidBaselineFormat, validateBaseline(bad));

    bad = base;
    bad.schema_version = 1;
    try std.testing.expectError(error.UnsupportedBaselineSchema, validateBaseline(bad));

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
    bad.provenance.zig_version = "0.17";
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
    bad.host_assumptions.zig_version_policy = "   ";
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

    // Phase ratio pairing & tolerance bounds.
    bad = base;
    var bad_ratios = try a.dupe(PhaseRatioCheck, base.phase_ratio_checks);
    bad_ratios[0].pairing = "unpaired_summary";
    bad.phase_ratio_checks = bad_ratios;
    try std.testing.expectError(error.InvalidPairing, validateBaseline(bad));

    bad_ratios[0].pairing = "per_iteration";
    bad_ratios[0].max_multiplier = 0.5;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].max_multiplier = 1.6;
    bad_ratios[0].additive_floor = -0.01;
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].additive_floor = 0.02;
    bad_ratios[0].baseline = std.math.nan(f64);
    try std.testing.expectError(error.InvalidTolerance, validateBaseline(bad));

    bad_ratios[0].baseline = 0.07;
    bad_ratios[0].unit = "ms";
    try std.testing.expectError(error.InvalidUnit, validateBaseline(bad));

    // Scaling check pairing and small_pages >= large_pages.
    bad = base;
    var bad_scaling = try a.dupe(ScalingCheck, base.scaling_checks);
    bad_scaling[0].pairing = "bogus";
    bad.scaling_checks = bad_scaling;
    try std.testing.expectError(error.InvalidPairing, validateBaseline(bad));

    bad_scaling[0].pairing = "unpaired_summary";
    bad_scaling[0].small_pages = 500;
    bad_scaling[0].large_pages = 500;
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

    // Malformed runner_profiles must fail closed.
    const valid_ov = [_]RatioOverride{.{
        .id = base.phase_ratio_checks[0].id,
        .baseline = 0.06,
        .max_multiplier = 1.5,
        .additive_floor = 0.01,
    }};
    bad = base;
    bad.runner_profiles = &.{.{
        .id = "default",
        .os_contains = &.{"Linux"},
        .phase_ratio_overrides = &valid_ov,
    }};
    try std.testing.expectError(error.InvalidRunnerProfile, validateBaseline(bad));

    bad = base;
    bad.runner_profiles = &.{.{
        .id = "empty-matcher",
        .phase_ratio_overrides = &valid_ov,
    }};
    try std.testing.expectError(error.InvalidRunnerProfile, validateBaseline(bad));

    bad = base;
    bad.runner_profiles = &.{.{
        .id = "empty-overrides",
        .os_contains = &.{"Linux"},
    }};
    try std.testing.expectError(error.InvalidRunnerProfile, validateBaseline(bad));

    bad = base;
    bad.runner_profiles = &.{.{
        .id = "orphan-check",
        .os_contains = &.{"Linux"},
        .phase_ratio_overrides = &.{.{
            .id = "nonexistent-check",
            .baseline = 0.06,
            .max_multiplier = 1.5,
            .additive_floor = 0.01,
        }},
    }};
    try std.testing.expectError(error.UnknownRunnerOverrideCheckId, validateBaseline(bad));

    bad = base;
    bad.runner_profiles = &.{
        .{ .id = "dup-prof", .os_contains = &.{"Linux"}, .phase_ratio_overrides = &valid_ov },
        .{ .id = "dup-prof", .os_contains = &.{"Darwin"}, .phase_ratio_overrides = &valid_ov },
    };
    try std.testing.expectError(error.DuplicateRunnerProfile, validateBaseline(bad));
}

test "runner_profiles select per-runner limits, fail closed on ambiguity, and update matched profile cleanly" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);
    var base = parsed.value;
    base.runner_profiles = &.{
        .{
            .id = "darwin-apple-m4",
            .os_contains = &.{"Darwin"},
            .cpu_contains = &.{"Apple M4"},
            .phase_ratio_overrides = &.{.{
                .id = "parent-500-cold-proof-pack-vs-render",
                .baseline = 0.0500,
                .max_multiplier = 1.2,
                .additive_floor = 0.0050, // limit = 0.0650 (stricter than default 0.1320)
            }},
        },
        .{
            .id = "linux-azure-epyc",
            .os_contains = &.{ "Linux", "-azure" },
            .cpu_contains = &.{"AMD EPYC"},
            .phase_ratio_overrides = &.{.{
                .id = "parent-500-cold-proof-pack-vs-render",
                .baseline = 0.1200,
                .max_multiplier = 1.4,
                .additive_floor = 0.0100, // limit = 0.1780
            }},
        },
    };
    try validateBaseline(base);

    // 1. Apple M4 report has proof_pack/render = 5.0/72.0 = 0.0694 -> passes default (0.1320)
    //    but FAILS darwin-apple-m4 profile limit (0.0650).
    {
        const m4_report = try makePassingReport(a);
        const verdict = try evaluateGate(a, base, m4_report, .{});
        try std.testing.expectEqualStrings("darwin-apple-m4", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        const text = try formatVerdict(a, verdict);
        try std.testing.expect(std.mem.indexOf(u8, text, "runner_profile=darwin-apple-m4") != null);
        try std.testing.expect(std.mem.indexOf(u8, text, "profile=darwin-apple-m4") != null);
    }

    // 2. Azure EPYC report with the exact same 0.0694 ratio matches linux-azure-epyc and PASSES.
    {
        var az_report = try makePassingReport(a);
        az_report.environment.os = "Linux runnervm 7.0.0-1020-azure x86_64 GNU/Linux";
        az_report.environment.cpu = "AMD EPYC 7763 64-Core Processor";
        const verdict = try evaluateGate(a, base, az_report, .{});
        try std.testing.expectEqualStrings("linux-azure-epyc", verdict.runner_profile);
        try std.testing.expect(verdict.ok);
    }

    // 3. Unmatched host falls back to "default" global envelope and PASSES.
    {
        var other_report = try makePassingReport(a);
        other_report.environment.os = "Linux workstation 6.12.0 x86_64 GNU/Linux";
        other_report.environment.cpu = "Intel Core Ultra";
        const verdict = try evaluateGate(a, base, other_report, .{});
        try std.testing.expectEqualStrings("default", verdict.runner_profile);
        try std.testing.expect(verdict.ok);
    }

    // 4. Overlapping runner profiles fail closed on ambiguous match.
    {
        var ambig_base = base;
        ambig_base.runner_profiles = &.{
            .{
                .id = "darwin-a",
                .os_contains = &.{"Darwin"},
                .phase_ratio_overrides = &.{.{
                    .id = "parent-500-cold-proof-pack-vs-render",
                    .baseline = 0.08,
                    .max_multiplier = 1.5,
                    .additive_floor = 0.01,
                }},
            },
            .{
                .id = "apple-b",
                .cpu_contains = &.{"Apple"},
                .phase_ratio_overrides = &.{.{
                    .id = "parent-500-cold-proof-pack-vs-render",
                    .baseline = 0.08,
                    .max_multiplier = 1.5,
                    .additive_floor = 0.01,
                }},
            },
        };
        const m4_report = try makePassingReport(a);
        const verdict = try evaluateGate(a, ambig_base, m4_report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expectEqualStrings("ambiguous", verdict.runner_profile);
        try std.testing.expectError(error.AmbiguousRunnerProfile, updateBaselineFromReport(a, ambig_base, m4_report, .{
            .reason = "ambiguous update",
            .allow_loosen = true,
        }));
    }

    // 5. updateBaselineFromReport updates matched profile override while preserving other profiles
    //    and keeping global fallback intact unless --keep-slower expands it.
    {
        const m4_report = try makePassingReport(a); // proof_pack/render = 0.0694 > m4 override 0.0500
        try std.testing.expectError(error.BaselineLooseningRequiresOptIn, updateBaselineFromReport(a, base, m4_report, .{
            .reason = "should refuse loosening m4 override",
        }));
        const updated = try updateBaselineFromReport(a, base, m4_report, .{
            .reason = "update m4 profile",
            .allow_loosen = true,
        });
        const reparsed = try parseBaseline(a, updated.json_bytes);
        try std.testing.expectEqual(@as(usize, 2), reparsed.value.runner_profiles.len);
        try std.testing.expectApproxEqAbs(@as(f64, 0.0694), reparsed.value.runner_profiles[0].phase_ratio_overrides[0].baseline, 0.0001);
        try std.testing.expectApproxEqAbs(@as(f64, 0.1200), reparsed.value.runner_profiles[1].phase_ratio_overrides[0].baseline, 0.0001);
        try std.testing.expectApproxEqAbs(@as(f64, 0.0700), reparsed.value.phase_ratio_checks[0].baseline, 0.0001);
    }
}

test "phase ratios pair by iteration index when numerator and denominator minima come from different iterations" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);

    // Case A (statistic="min"):
    // - iter 2 has min(num)=4.0 with den=10.0 -> paired=0.40
    // - iter 3 has num=5.0 with min(den)=8.0 -> paired=0.625
    // - iter 4..11 have num=8.0, den=16.0 -> paired=0.50
    // Unpaired min(num)/min(den) = 4.0/8.0 = 0.50 (> limit 0.45), whereas
    // true paired min(num_k/den_k) = 0.40 (<= limit 0.45).
    {
        var base = parsed.value;
        const ratios = try a.dupe(PhaseRatioCheck, base.phase_ratio_checks);
        ratios[0].statistic = "min";
        ratios[0].baseline = 0.40;
        ratios[0].max_multiplier = 1.1;
        ratios[0].additive_floor = 0.01; // limit = 0.45
        base.phase_ratio_checks = ratios;

        var report = try makePassingReport(a);
        const samples = try a.dupe(ReportSample, report.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                if (s.iteration == 2) {
                    s.proof_pack_ms = 4.0;
                    s.render_ms = 10.0;
                } else if (s.iteration == 3) {
                    s.proof_pack_ms = 5.0;
                    s.render_ms = 8.0;
                } else {
                    s.proof_pack_ms = 8.0;
                    s.render_ms = 16.0;
                }
            }
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.render_ms = 0.05;
            }
        }
        report.samples = samples;

        const verdict = try evaluateGate(a, base, report, .{});
        var found = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-proof-pack-vs-render")) {
                found = true;
                try std.testing.expect(ch.ok);
                try std.testing.expectApproxEqAbs(@as(f64, 0.40), ch.measured.?, 1e-6);
            }
        }
        try std.testing.expect(found);
    }

    // Case B (statistic="median"):
    // - iter 2..6 (5 iters): num=10.0, den=10.0 -> paired=1.0
    // - iter 7 (1 iter):     num=10.0, den=100.0 -> paired=0.1
    // - iter 8..11 (4 iters): num=100.0, den=100.0 -> paired=1.0
    // Unpaired median(num)/median(den) = 10.0/55.0 = 0.1818 (false PASS under
    // limit 0.50), whereas true paired median(num_k/den_k) = 1.0 (must FAIL).
    {
        var base = parsed.value;
        const ratios = try a.dupe(PhaseRatioCheck, base.phase_ratio_checks);
        ratios[0].statistic = "median";
        ratios[0].baseline = 0.25;
        ratios[0].max_multiplier = 2.0;
        ratios[0].additive_floor = 0.0; // limit = 0.50
        base.phase_ratio_checks = ratios;

        var report = try makePassingReport(a);
        const samples = try a.dupe(ReportSample, report.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                if (s.iteration <= 6) {
                    s.proof_pack_ms = 10.0;
                    s.render_ms = 10.0;
                } else if (s.iteration == 7) {
                    s.proof_pack_ms = 10.0;
                    s.render_ms = 100.0;
                } else {
                    s.proof_pack_ms = 100.0;
                    s.render_ms = 100.0;
                }
            }
        }
        report.samples = samples;

        const verdict = try evaluateGate(a, base, report, .{});
        try std.testing.expect(!verdict.ok);
        var found = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-proof-pack-vs-render")) {
                found = true;
                try std.testing.expect(!ch.ok);
                try std.testing.expectApproxEqAbs(@as(f64, 1.0), ch.measured.?, 1e-6);
            }
        }
        try std.testing.expect(found);
    }

    // Case C: shifted/unmatched iteration indices across scenarios fail closed.
    {
        var report = try makePassingReport(a);
        const samples = try a.dupe(ReportSample, report.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.iteration += 1; // 3..12 vs cold 2..11 -> unmatched iteration set
            }
        }
        report.samples = samples;
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(!verdict.ok);
        var failed_leaf = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-leaf-render-vs-cold-render") and !ch.ok) {
                failed_leaf = true;
                try std.testing.expect(std.mem.indexOf(u8, ch.detail, "unmatched non-warmup iteration set") != null);
            }
        }
        try std.testing.expect(failed_leaf);
    }

    // Case D: extra unmatched numerator iteration (iter 12) must fail closed, not be silently skipped.
    {
        var report = try makePassingReport(a);
        var samples: std.ArrayList(ReportSample) = .empty;
        try samples.appendSlice(a, report.samples);
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = 12,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 40.0,
            .fingerprint_ms = 18.0,
            .dependency_expand_ms = 0.05,
            .render_ms = 0.4,
        });
        report.samples = try samples.toOwnedSlice(a);
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(!verdict.ok);
        var failed_leaf = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-leaf-render-vs-cold-render") and !ch.ok) {
                failed_leaf = true;
                try std.testing.expect(std.mem.indexOf(u8, ch.detail, "unmatched non-warmup iteration set") != null);
            }
        }
        try std.testing.expect(failed_leaf);
        try std.testing.expectError(error.InvalidMeasuredValue, updateBaselineFromReport(a, parsed.value, report, .{ .reason = "reject unmatched numerator" }));
    }

    // Case E: extra unmatched denominator iteration (iter 12) must fail closed on the denominator side too.
    {
        var report = try makePassingReport(a);
        var samples: std.ArrayList(ReportSample) = .empty;
        try samples.appendSlice(a, report.samples);
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = 12,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 100.0,
            .parse_ms = 12.0,
            .render_ms = 72.0,
            .proof_pack_ms = 5.0,
        });
        report.samples = try samples.toOwnedSlice(a);
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(!verdict.ok);
        var failed_leaf = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-leaf-render-vs-cold-render") and !ch.ok) {
                failed_leaf = true;
                try std.testing.expect(std.mem.indexOf(u8, ch.detail, "unmatched non-warmup iteration set") != null);
            }
        }
        try std.testing.expect(failed_leaf);
    }

    // Case F: equal-length (n=11 >= 10) mismatched extra iterations (num iter 12 vs den iter 13) must fail closed.
    {
        var report = try makePassingReport(a);
        var samples: std.ArrayList(ReportSample) = .empty;
        try samples.appendSlice(a, report.samples);
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = 12,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 40.0,
            .fingerprint_ms = 18.0,
            .dependency_expand_ms = 0.05,
            .render_ms = 0.4,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = 13,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 100.0,
            .parse_ms = 12.0,
            .render_ms = 72.0,
            .proof_pack_ms = 5.0,
        });
        report.samples = try samples.toOwnedSlice(a);
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(!verdict.ok);
        var failed_leaf = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-leaf-render-vs-cold-render") and !ch.ok) {
                failed_leaf = true;
                try std.testing.expect(std.mem.indexOf(u8, ch.detail, "unmatched non-warmup iteration set") != null);
            }
        }
        try std.testing.expect(failed_leaf);
    }
}

test "zig version policy permits patch drift within minor series and rejects minor mismatch" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();

    const parsed = try parseBaseline(a, valid_baseline_json);

    // CI 0.17.0 vs baseline 0.17.1 -> PASS.
    {
        var report = try makePassingReport(a);
        report.environment.zig = "0.17.0";
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(verdict.ok);
    }

    // Minor version change 0.18.0 vs baseline 0.17.1 -> FAIL.
    {
        var report = try makePassingReport(a);
        report.environment.zig = "0.18.0";
        const verdict = try evaluateGate(a, parsed.value, report, .{});
        try std.testing.expect(!verdict.ok);
        var failed_zig = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "zig-minor-series") and !ch.ok) failed_zig = true;
        }
        try std.testing.expect(failed_zig);
    }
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
        }
        report.summaries = sums;
        const samples = try a.dupe(ReportSample, report.samples);
        for (samples) |*s| {
            if (s.warmup) continue;
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.render_ms = 25.0; // leaf render regressed to >8% of cold render
            }
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 300.0; // 50x scaling from 50p -> 500p
            }
        }
        report.samples = samples;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(verdict.failed_checks >= 3);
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
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "page_reads")) {
                s.min = 499;
                s.max = 500;
            }
        }
        report.summaries = sums;
        const samples = try a.dupe(ReportSample, report.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 0.0;
            }
        }
        report.samples = samples;
        const verdict = try evaluateGate(a, baseline, report, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(verdict.failed_checks >= 3);
    }
}

test "updateBaselineFromReport requires explicit opt-in to loosen and enforces clean tree, reason, keep-slower, and only-tighten" {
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
    try std.testing.expectError(error.ConflictingUpdateModes, updateBaselineFromReport(a, baseline, clean_report, .{
        .reason = "test",
        .allow_loosen = true,
        .only_tighten = true,
    }));
    try std.testing.expectError(error.ConflictingUpdateModes, updateBaselineFromReport(a, baseline, clean_report, .{
        .reason = "test",
        .allow_loosen = true,
        .keep_slower = true,
    }));

    // Dirty tree rejected unless allow_dirty is explicitly set.
    var dirty_report = try makePassingReport(a);
    dirty_report.environment.git_status = " M src/compile.zig";
    try std.testing.expectError(error.DirtyCheckoutReport, updateBaselineFromReport(a, baseline, dirty_report, .{ .reason = "test" }));

    // Prepare a report with one slower ratio (0.15 > 0.07) and one tighter counter (1800 < 2015).
    var slower_report = try makePassingReport(a);
    const sums = try a.dupe(ReportSummary, slower_report.summaries);
    for (sums) |*s| {
        if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "output_reads")) {
            s.max = 1800; // faster than 2015 baseline
        }
    }
    slower_report.summaries = sums;
    const samples = try a.dupe(ReportSample, slower_report.samples);
    for (samples) |*s| {
        if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
            s.proof_pack_ms = 10.8; // 10.8 / 72.0 = 0.15 ratio > 0.07 baseline
        }
    }
    slower_report.samples = samples;

    // Default update (no --allow-loosen / --keep-slower / --only-tighten) MUST refuse loosening.
    try std.testing.expectError(error.BaselineLooseningRequiresOptIn, updateBaselineFromReport(a, baseline, slower_report, .{
        .reason = "Accidental loosening without opt-in",
    }));

    // Explicit --allow-loosen permits replacing with the slower measured value.
    const loosened = try updateBaselineFromReport(a, baseline, slower_report, .{
        .reason = "Intentional re-anchor with --allow-loosen",
        .allow_loosen = true,
    });
    const loosened_parsed = try parseBaseline(a, loosened.json_bytes);
    try std.testing.expectEqual(@as(u64, 1800), loosened_parsed.value.counter_checks[1].baseline);
    try std.testing.expectApproxEqAbs(@as(f64, 0.15), loosened_parsed.value.phase_ratio_checks[0].baseline, 0.0001);

    // --keep-slower merges hosts and keeps max across host classes.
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

    // Blank CPU in legacy report normalizes cleanly to "unspecified".
    var legacy_report = try makePassingReport(a);
    legacy_report.environment.cpu = "";
    const legacy_updated = try updateBaselineFromReport(a, baseline, legacy_report, .{
        .reason = "Merge legacy Ubuntu report with blank cpu",
        .keep_slower = true,
    });
    const legacy_parsed = try parseBaseline(a, legacy_updated.json_bytes);
    try std.testing.expectEqualStrings("unspecified", legacy_parsed.value.provenance.measured_hosts[1].cpu);

    // Refreshed baseline round-trips cleanly against a strictly non-loosening report.
    var tighter_report = try makePassingReport(a);
    const tighter_sums = try a.dupe(ReportSummary, tighter_report.summaries);
    for (tighter_sums) |*s| {
        if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "hash_bytes")) {
            s.median = 617221;
            s.min = 617221;
            s.max = 617221;
        }
    }
    tighter_report.summaries = tighter_sums;
    const direct = try updateBaselineFromReport(a, baseline, tighter_report, .{
        .reason = "Refresh baseline from clean run",
    });
    const direct_parsed = try parseBaseline(a, direct.json_bytes);
    const verdict = try evaluateGate(a, direct_parsed.value, tighter_report, .{});
    try std.testing.expect(verdict.ok);
}

fn makeCheckedInSyntheticReport(a: std.mem.Allocator, base: Baseline) !Report {
    var corpora: std.ArrayList(ReportCorpus) = .empty;
    for (base.corpora) |c| {
        try corpora.append(a, .{ .profile = c.profile, .pages = c.pages, .sha256 = c.sha256 });
    }

    var summaries: std.ArrayList(ReportSummary) = .empty;
    for (base.corpora) |c| {
        for (base.required_phases) |rp| {
            for (rp.phases) |phase| {
                const metric = try std.fmt.allocPrint(a, "{s}_ms", .{phase});
                try summaries.append(a, .{
                    .profile = c.profile,
                    .pages = c.pages,
                    .scenario = rp.scenario,
                    .metric = metric,
                    .n = 10,
                    .median = 1.0,
                    .min = 1.0,
                    .max = 1.0,
                });
            }
        }
    }
    for (base.counter_checks) |cc| {
        const v: f64 = @floatFromInt(cc.baseline);
        try summaries.append(a, .{
            .profile = cc.profile,
            .pages = cc.pages,
            .scenario = cc.scenario,
            .metric = cc.metric,
            .n = 10,
            .median = v,
            .min = v,
            .max = v,
        });
    }

    // Build realistic non-warmup samples matching the post-#1238 integrated tree's
    // proportions (ubuntu-latest Azure EPYC 7763 run 48224265487) so every
    // phase_ratio_check and scaling_check in ci-gate-v2.json passes cleanly.
    var samples: std.ArrayList(ReportSample) = .empty;
    for (2..12) |it| {
        try samples.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 14.0,
            .timings_total_ms = 13.00,
            .scan_ms = 0.20,
            .parse_ms = 0.902,
            .graph_validate_ms = 0.035,
            .dependency_resolve_ms = 0.55,
            .fingerprint_ms = 1.00,
            .render_ms = 3.616,
            .heading_harvest_ms = 0.005,
            .search_ms = 1.142,
            .link_audit_ms = 0.155,
            .inventory_ms = 0.191,
            .stage_commit_ms = 0.035,
            .evidence_state_ms = 0.02,
            .checks_ms = 2.437,
            .claims_ms = 0.12,
            .touches_ms = 0.42,
            .proof_pack_ms = 1.295,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 12.0,
            .timings_total_ms = 11.39,
            .scan_ms = 0.20,
            .parse_ms = 0.902,
            .graph_validate_ms = 0.035,
            .dependency_resolve_ms = 0.55,
            .fingerprint_ms = 1.428,
            .dependency_expand_ms = 0.01,
            .render_ms = 0.30,
            .heading_harvest_ms = 0.005,
            .search_ms = 1.142,
            .link_audit_ms = 0.155,
            .inventory_ms = 0.191,
            .stage_commit_ms = 0.78,
            .evidence_state_ms = 0.25,
            .checks_ms = 2.437,
            .claims_ms = 0.12,
            .touches_ms = 0.42,
            .proof_pack_ms = 1.295,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-cascade",
            .wall_ms = 15.0,
            .timings_total_ms = 13.68,
            .scan_ms = 0.20,
            .parse_ms = 0.902,
            .graph_validate_ms = 0.035,
            .dependency_resolve_ms = 0.55,
            .fingerprint_ms = 1.417,
            .dependency_expand_ms = 0.014,
            .render_ms = 2.192,
            .heading_harvest_ms = 0.005,
            .search_ms = 1.142,
            .link_audit_ms = 0.155,
            .inventory_ms = 0.191,
            .stage_commit_ms = 0.95,
            .evidence_state_ms = 0.25,
            .checks_ms = 2.437,
            .claims_ms = 0.12,
            .touches_ms = 0.42,
            .proof_pack_ms = 1.295,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 50,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-include",
            .wall_ms = 22.0,
            .timings_total_ms = 20.51,
            .scan_ms = 0.20,
            .parse_ms = 0.902,
            .graph_validate_ms = 0.035,
            .dependency_resolve_ms = 0.55,
            .fingerprint_ms = 1.02,
            .dependency_expand_ms = 0.00011,
            .render_ms = 3.644,
            .heading_harvest_ms = 0.005,
            .search_ms = 1.142,
            .link_audit_ms = 0.155,
            .inventory_ms = 0.191,
            .stage_commit_ms = 5.962,
            .evidence_state_ms = 0.25,
            .checks_ms = 2.437,
            .claims_ms = 0.12,
            .touches_ms = 0.42,
            .proof_pack_ms = 1.295,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 122.0,
            .timings_total_ms = 118.49,
            .scan_ms = 1.354,
            .parse_ms = 8.724,
            .graph_validate_ms = 0.339, // post-#1225/#1226/#1229 (~0.0085 vs post-#1238 render)
            .dependency_resolve_ms = 5.525,
            .fingerprint_ms = 9.998,
            .render_ms = 40.046,
            .heading_harvest_ms = 0.005,
            .search_ms = 9.784,
            .link_audit_ms = 1.520,
            .inventory_ms = 0.815,
            .stage_commit_ms = 0.037,
            .evidence_state_ms = 0.02,
            .checks_ms = 21.164,
            .claims_ms = 1.151,
            .touches_ms = 4.044,
            .proof_pack_ms = 8.345,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 88.0,
            .timings_total_ms = 85.52,
            .scan_ms = 1.354,
            .parse_ms = 8.724,
            .graph_validate_ms = 0.339,
            .dependency_resolve_ms = 5.525,
            .fingerprint_ms = 14.307,
            .dependency_expand_ms = 0.050,
            .render_ms = 0.353,
            .heading_harvest_ms = 0.005,
            .search_ms = 9.784,
            .link_audit_ms = 1.520,
            .inventory_ms = 0.815,
            .stage_commit_ms = 0.820,
            .evidence_state_ms = 1.10,
            .checks_ms = 21.164,
            .claims_ms = 1.151,
            .touches_ms = 4.044,
            .proof_pack_ms = 8.345,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-cascade",
            .wall_ms = 110.0,
            .timings_total_ms = 106.38,
            .scan_ms = 1.354,
            .parse_ms = 8.724,
            .graph_validate_ms = 0.339,
            .dependency_resolve_ms = 5.525,
            .fingerprint_ms = 14.297,
            .dependency_expand_ms = 0.132, // post-#1236 (~0.0033 vs post-#1238 render)
            .render_ms = 20.863,
            .heading_harvest_ms = 0.005,
            .search_ms = 9.784,
            .link_audit_ms = 1.520,
            .inventory_ms = 0.815,
            .stage_commit_ms = 1.067,
            .evidence_state_ms = 1.10,
            .checks_ms = 21.164,
            .claims_ms = 1.151,
            .touches_ms = 4.044,
            .proof_pack_ms = 8.345,
        });
        try samples.append(a, .{
            .profile = "parent",
            .pages = 500,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-include",
            .wall_ms = 185.0,
            .timings_total_ms = 181.64,
            .scan_ms = 1.354,
            .parse_ms = 8.724,
            .graph_validate_ms = 0.339,
            .dependency_resolve_ms = 5.525,
            .fingerprint_ms = 10.215,
            .dependency_expand_ms = 0.00032, // post-#1236 all-dirty short-circuit
            .render_ms = 39.830,
            .heading_harvest_ms = 0.005,
            .search_ms = 9.784,
            .link_audit_ms = 1.520,
            .inventory_ms = 0.815,
            .stage_commit_ms = 55.279,
            .evidence_state_ms = 1.10,
            .checks_ms = 21.164,
            .claims_ms = 1.151,
            .touches_ms = 4.044,
            .proof_pack_ms = 8.345,
        });
        try samples.append(a, .{
            .profile = "full-nav",
            .pages = 100,
            .iteration = it,
            .warmup = false,
            .scenario = "cold",
            .wall_ms = 45.0,
            .timings_total_ms = 42.77,
            .scan_ms = 0.30,
            .parse_ms = 1.760,
            .graph_validate_ms = 0.06,
            .dependency_resolve_ms = 1.10,
            .fingerprint_ms = 2.00,
            .render_ms = 10.193,
            .heading_harvest_ms = 0.005,
            .search_ms = 4.112,
            .link_audit_ms = 3.037,
            .inventory_ms = 0.30,
            .stage_commit_ms = 0.031,
            .evidence_state_ms = 0.02,
            .checks_ms = 14.963,
            .claims_ms = 0.25,
            .touches_ms = 0.85,
            .proof_pack_ms = 2.065,
        });
        try samples.append(a, .{
            .profile = "full-nav",
            .pages = 100,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-leaf",
            .wall_ms = 35.0,
            .timings_total_ms = 33.0,
            .scan_ms = 0.30,
            .parse_ms = 1.760,
            .graph_validate_ms = 0.06,
            .dependency_resolve_ms = 1.10,
            .fingerprint_ms = 2.90,
            .dependency_expand_ms = 0.02,
            .render_ms = 0.247,
            .heading_harvest_ms = 0.005,
            .search_ms = 4.112,
            .link_audit_ms = 3.037,
            .inventory_ms = 0.30,
            .stage_commit_ms = 0.80,
            .evidence_state_ms = 0.40,
            .checks_ms = 14.963,
            .claims_ms = 0.25,
            .touches_ms = 0.85,
            .proof_pack_ms = 2.065,
        });
        try samples.append(a, .{
            .profile = "full-nav",
            .pages = 100,
            .iteration = it,
            .warmup = false,
            .scenario = "incremental-include",
            .wall_ms = 60.0,
            .timings_total_ms = 57.235,
            .scan_ms = 0.30,
            .parse_ms = 1.760,
            .graph_validate_ms = 0.06,
            .dependency_resolve_ms = 1.10,
            .fingerprint_ms = 2.05,
            .dependency_expand_ms = 0.00015,
            .render_ms = 10.312,
            .heading_harvest_ms = 0.005,
            .search_ms = 4.112,
            .link_audit_ms = 3.037,
            .inventory_ms = 0.30,
            .stage_commit_ms = 10.683,
            .evidence_state_ms = 0.40,
            .checks_ms = 14.963,
            .claims_ms = 0.25,
            .touches_ms = 0.85,
            .proof_pack_ms = 2.065,
        });
    }

    return .{
        .schema_version = 2,
        .environment = .{
            .recorded_at_utc = "2026-12-09T03:53:20Z",
            .os = "Linux runnervm5g69j 7.0.0-1020-azure #21-Ubuntu SMP PREEMPT Tue Oct 27 22:34:38 UTC 2026 x86_64 GNU/Linux",
            .cpu = "AMD EPYC 7763 64-Core Processor",
            .logical_cpus = 4,
            .zig = "0.17.0",
            .commit = base.provenance.commit,
            .git_status = "",
            .optimization = "ReleaseFast",
            .jobs = 1,
        },
        .boris_version = base.provenance.boris_version,
        .binary_sha256 = base.provenance.binary_sha256,
        .corpus_version = 2,
        .corpora = try corpora.toOwnedSlice(a),
        .runs = 10,
        .warmup = 2,
        .samples = try samples.toOwnedSlice(a),
        .summaries = try summaries.toOwnedSlice(a),
    };
}

fn makeCheckedInAwsXeonReport(a: std.mem.Allocator, base: Baseline) !Report {
    // Anchored to post-#1238 AWS Xeon 6975P-C paired A/B run 48237914575 (parent:500 + parent:50).
    var rep = try makeCheckedInSyntheticReport(a, base);
    rep.environment.os = "Linux ip-10-0-143-10 7.0.0-1018-aws #19-Ubuntu SMP PREEMPT Tue Nov 10 20:30:58 UTC 2026 x86_64 GNU/Linux";
    rep.environment.cpu = "Intel(R) Xeon(R) 6975P-C";
    const samples = try a.dupe(ReportSample, rep.samples);
    for (samples) |*s| {
        if (s.warmup) continue;
        if (std.mem.eql(u8, s.profile, "parent") and s.pages == 50) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 1.829;
                s.stage_commit_ms = 0.010;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.render_ms = 1.583;
                s.stage_commit_ms = 0.340;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.render_ms = 1.868;
                s.stage_commit_ms = 0.955;
            }
        } else if (std.mem.eql(u8, s.profile, "parent") and s.pages == 500) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.timings_total_ms = 69.71;
                s.scan_ms = 0.738;
                s.parse_ms = 5.182;
                s.graph_validate_ms = 0.234;
                s.dependency_resolve_ms = 3.781;
                s.fingerprint_ms = 6.625;
                s.render_ms = 19.829;
                s.search_ms = 7.123;
                s.link_audit_ms = 1.139;
                s.inventory_ms = 0.565;
                s.stage_commit_ms = 0.010;
                s.checks_ms = 14.312;
                s.claims_ms = 0.896;
                s.touches_ms = 3.004;
                s.proof_pack_ms = 6.294;
            } else if (std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.timings_total_ms = 52.51;
                s.parse_ms = 5.182;
                s.fingerprint_ms = 8.684;
                s.dependency_expand_ms = 0.036;
                s.render_ms = 0.235;
                s.stage_commit_ms = 0.339;
                s.checks_ms = 14.404;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.timings_total_ms = 67.30;
                s.parse_ms = 5.182;
                s.fingerprint_ms = 8.619;
                s.dependency_expand_ms = 0.095;
                s.render_ms = 15.123;
                s.stage_commit_ms = 0.340;
                s.checks_ms = 14.394;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.timings_total_ms = 80.50;
                s.parse_ms = 5.182;
                s.fingerprint_ms = 6.720;
                s.dependency_expand_ms = 0.0001;
                s.render_ms = 19.665;
                s.stage_commit_ms = 9.252;
                s.checks_ms = 14.400;
            }
        }
    }
    rep.samples = samples;
    return rep;
}

fn makeCheckedInEpyc9v74StalledReport(a: std.mem.Allocator, base: Baseline) !Report {
    // Anchored to real Azure EPYC 9V74 run 48235800710 where 5 of 10 iterations hit
    // 224-405ms Azure ext4 writeback stalls while min stayed at 72.21ms.
    const stalled_sc = [_]f64{ 405.67, 224.41, 401.29, 264.67, 289.00, 72.21, 72.40, 98.59, 73.97, 73.13 };
    var rep = try makeCheckedInSyntheticReport(a, base);
    rep.environment.cpu = "AMD EPYC 9V74 80-Core Processor";
    const samples = try a.dupe(ReportSample, rep.samples);
    for (samples) |*s| {
        if (s.warmup) continue;
        if (std.mem.eql(u8, s.profile, "parent") and s.pages == 50) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 2.535;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.render_ms = 1.702;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.render_ms = 2.569;
                s.stage_commit_ms = if (s.iteration == 2) 43.45 else 7.79;
            }
        } else if (std.mem.eql(u8, s.profile, "parent") and s.pages == 500) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.timings_total_ms = 88.78;
                s.scan_ms = 1.178;
                s.parse_ms = 7.018;
                s.graph_validate_ms = 0.288;
                s.dependency_resolve_ms = 4.629;
                s.fingerprint_ms = 7.635;
                s.render_ms = 28.257;
                s.search_ms = 7.556;
                s.link_audit_ms = 1.297;
                s.inventory_ms = 0.644;
                s.stage_commit_ms = 0.020;
                s.checks_ms = 18.446;
                s.claims_ms = 0.918;
                s.touches_ms = 3.117;
                s.proof_pack_ms = 7.776;
            } else if (std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.timings_total_ms = 65.55;
                s.fingerprint_ms = 11.713;
                s.dependency_expand_ms = 0.042;
                s.render_ms = 0.308;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.timings_total_ms = 77.20;
                s.fingerprint_ms = 11.738;
                s.dependency_expand_ms = 0.113;
                s.render_ms = 16.180;
                s.stage_commit_ms = 1.037;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                const sc_ms = stalled_sc[s.iteration - 2];
                s.render_ms = 28.014;
                s.stage_commit_ms = sc_ms;
                s.timings_total_ms = 88.78 + sc_ms;
            }
        }
    }
    rep.samples = samples;
    return rep;
}

fn makeCheckedInAppleM4Report(a: std.mem.Allocator, base: Baseline) !Report {
    var rep = try makeCheckedInSyntheticReport(a, base);
    rep.environment.os = "Darwin drawmeanelephant.local 27.3.0 Darwin Kernel Version 27.3.0 arm64";
    rep.environment.cpu = "Apple M4";
    rep.environment.logical_cpus = 10;
    rep.environment.zig = "0.17.1";
    const samples = try a.dupe(ReportSample, rep.samples);
    for (samples) |*s| {
        if (s.warmup) continue;
        if (std.mem.eql(u8, s.profile, "parent") and s.pages == 50) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 3.359;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.render_ms = 0.969;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.render_ms = 3.329;
                s.stage_commit_ms = 4.558;
            }
        } else if (std.mem.eql(u8, s.profile, "parent") and s.pages == 500) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.timings_total_ms = 86.679;
                s.scan_ms = 0.778;
                s.parse_ms = 9.572;
                s.graph_validate_ms = 0.142;
                s.dependency_resolve_ms = 2.825;
                s.fingerprint_ms = 3.646;
                s.render_ms = 32.290;
                s.search_ms = 5.164;
                s.link_audit_ms = 0.695;
                s.inventory_ms = 0.476;
                s.stage_commit_ms = 0.132;
                s.checks_ms = 16.558;
                s.claims_ms = 0.691;
                s.touches_ms = 1.886;
                s.proof_pack_ms = 4.349;
            } else if (std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.timings_total_ms = 57.388;
                s.fingerprint_ms = 9.586;
                s.dependency_expand_ms = 0.019;
                s.render_ms = 0.181;
            } else if (std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                s.timings_total_ms = 69.358;
                s.fingerprint_ms = 11.983;
                s.dependency_expand_ms = 0.065;
                s.render_ms = 8.813;
                s.stage_commit_ms = 0.523;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.timings_total_ms = 133.385;
                s.render_ms = 31.868;
                s.stage_commit_ms = 41.037;
            }
        } else if (std.mem.eql(u8, s.profile, "full-nav") and s.pages == 100) {
            if (std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 11.500;
                s.search_ms = 2.276;
                s.link_audit_ms = 1.556;
                s.checks_ms = 8.150;
                s.proof_pack_ms = 1.324;
            } else if (std.mem.eql(u8, s.scenario, "incremental-include")) {
                s.stage_commit_ms = 8.860;
            }
        }
    }
    rep.samples = samples;
    return rep;
}

fn hasFailedCheck(verdict: GateVerdict, id: []const u8) bool {
    for (verdict.checks) |ch| {
        if (std.mem.eql(u8, ch.id, id) and !ch.ok) return true;
    }
    return false;
}

test "checked-in CI baseline parses and rejects realistic regressions across Azure EPYC, AWS Xeon, and Apple M4 runner classes" {
    var arena = std.heap.ArenaAllocator.init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const bytes = @embedFile("baselines/ci-gate-v2.json");
    const parsed = try parseBaseline(a, bytes);
    const base = parsed.value;
    try std.testing.expectEqualStrings("ci-gate-v2", base.name);
    try std.testing.expectEqual(@as(usize, 3), base.corpora.len);
    try std.testing.expectEqual(@as(usize, 4), base.required_phases.len);
    for (base.required_phases) |rp| {
        const expected_len: usize = if (std.mem.eql(u8, rp.scenario, "cold")) 16 else 17;
        try std.testing.expectEqual(expected_len, rp.phases.len);
        try std.testing.expect(inList(rp.phases, "evidence_state"));
    }
    try std.testing.expectEqual(@as(usize, 5), base.runner_profiles.len);

    // Baseline-matching synthetic reports across all calibrated runner classes + default must pass 100% (142/142).
    {
        const az_report = try makeCheckedInSyntheticReport(a, base);
        const az_verdict = try evaluateGate(a, base, az_report, .{});
        try std.testing.expect(az_verdict.ok);
        try std.testing.expectEqualStrings("linux-azure-epyc-7763", az_verdict.runner_profile);
        try std.testing.expectEqual(@as(usize, 142), az_verdict.total_checks);

        const aws_report = try makeCheckedInAwsXeonReport(a, base);
        const aws_verdict = try evaluateGate(a, base, aws_report, .{});
        try std.testing.expect(aws_verdict.ok);
        try std.testing.expectEqualStrings("linux-aws-xeon-6975p", aws_verdict.runner_profile);
        try std.testing.expectEqual(@as(usize, 142), aws_verdict.total_checks);

        // Disk-stalled EPYC 9V74 (5/10 iterations 224-405ms, real run 48235800710) must PASS under min-statistic.
        const z4_report = try makeCheckedInEpyc9v74StalledReport(a, base);
        const z4_verdict = try evaluateGate(a, base, z4_report, .{});
        try std.testing.expect(z4_verdict.ok);
        try std.testing.expectEqualStrings("linux-azure-epyc-9v74", z4_verdict.runner_profile);

        const m4_report = try makeCheckedInAppleM4Report(a, base);
        const m4_verdict = try evaluateGate(a, base, m4_report, .{});
        try std.testing.expect(m4_verdict.ok);
        try std.testing.expectEqualStrings("darwin-apple-m4", m4_verdict.runner_profile);

        var generic_report = try makeCheckedInSyntheticReport(a, base);
        generic_report.environment.os = "Linux workstation 6.12.0 x86_64 GNU/Linux";
        generic_report.environment.cpu = "Generic x86_64";
        const def_verdict = try evaluateGate(a, base, generic_report, .{});
        try std.testing.expect(def_verdict.ok);
        try std.testing.expectEqualStrings("default", def_verdict.runner_profile);
    }

    // 1. Pre-optimization graph_validate regression (a9096ecd: 0.0173 macOS / 0.0298 Ubuntu) must FAIL.
    for ([_]f64{ 0.0173, 0.0298 }) |pre_opt_ratio| {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                s.graph_validate_ms = s.render_ms.? * pre_opt_ratio;
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_gv = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-graph-validate-vs-render") and !ch.ok) failed_gv = true;
        }
        try std.testing.expect(failed_gv);
    }

    // 2. Realistic 2x incremental-leaf total regression (from 0.66 -> 1.32 or 0.72 -> 1.44) must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf")) {
                s.timings_total_ms = 118.49 * 1.32;
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_leaf = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-leaf-total-vs-cold-total") and !ch.ok) failed_leaf = true;
        }
        try std.testing.expect(failed_leaf);
    }

    // 3. Realistic 30x scaling regression on a 10x corpus must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                s.render_ms = 3.616 * 30.0; // 30x scaling from 50p -> 500p
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_scale = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-cold-render-50-to-500") and !ch.ok) failed_scale = true;
        }
        try std.testing.expect(failed_scale);
    }

    // 4. Pre-#1236 (#1207) dependency_expand regression (cascade 0.1449 and include 1.2512
    // scaled by current cold.render_ms, with internally consistent timings_total_ms) must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                const old_de = s.dependency_expand_ms.?;
                const new_de = 40.046 * 0.1449;
                s.dependency_expand_ms = new_de;
                s.timings_total_ms = s.timings_total_ms.? + (new_de - old_de);
            } else if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_de = s.dependency_expand_ms.?;
                const new_de = 40.046 * 1.2512;
                s.dependency_expand_ms = new_de;
                s.timings_total_ms = s.timings_total_ms.? + (new_de - old_de);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_cascade = false;
        var failed_include = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cascade-dependency-expand-vs-cold-render") and !ch.ok) failed_cascade = true;
            if (std.mem.eql(u8, ch.id, "parent-500-include-dependency-expand-vs-cold-render") and !ch.ok) failed_include = true;
        }
        try std.testing.expect(failed_cascade);
        try std.testing.expect(failed_include);
    }

    // 5. Pre-#1237 (#1206) output_reads / output_hashes counter regression must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const sums = try a.dupe(ReportSummary, reg.summaries);
        for (sums) |*s| {
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "output_reads")) {
                s.max = 2015;
                s.median = 2015;
                s.min = 2015;
            } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf") and std.mem.eql(u8, s.metric, "output_reads")) {
                s.max = 3026;
                s.median = 3026;
                s.min = 3026;
            } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-leaf") and std.mem.eql(u8, s.metric, "output_hashes")) {
                s.max = 2019;
                s.median = 2019;
                s.min = 2019;
            }
        }
        reg.summaries = sums;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_cold_reads = false;
        var failed_leaf_reads = false;
        var failed_leaf_hashes = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-output_reads") and !ch.ok) failed_cold_reads = true;
            if (std.mem.eql(u8, ch.id, "parent-500-incremental-leaf-output_reads") and !ch.ok) failed_leaf_reads = true;
            if (std.mem.eql(u8, ch.id, "parent-500-incremental-leaf-output_hashes") and !ch.ok) failed_leaf_hashes = true;
        }
        try std.testing.expect(failed_cold_reads);
        try std.testing.expect(failed_leaf_reads);
        try std.testing.expect(failed_leaf_hashes);
    }

    // 6. Pre-#1238 (#1211) incremental-cascade unchanged-page-reuse counter regression must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const sums = try a.dupe(ReportSummary, reg.summaries);
        for (sums) |*s| {
            if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "output_reads")) {
                s.max = 1523;
                s.median = 1523;
                s.min = 1523;
            } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "output_hashes")) {
                s.max = 1519;
                s.median = 1519;
                s.min = 1519;
            } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "committed_files")) {
                s.max = 504;
                s.median = 504;
                s.min = 504;
            }
        }
        reg.summaries = sums;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_casc_reads = false;
        var failed_casc_hashes = false;
        var failed_casc_commits = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-incremental-cascade-output_reads") and !ch.ok) failed_casc_reads = true;
            if (std.mem.eql(u8, ch.id, "parent-500-incremental-cascade-output_hashes") and !ch.ok) failed_casc_hashes = true;
            if (std.mem.eql(u8, ch.id, "parent-500-incremental-cascade-committed_files") and !ch.ok) failed_casc_commits = true;
        }
        try std.testing.expect(failed_casc_reads);
        try std.testing.expect(failed_casc_hashes);
        try std.testing.expect(failed_casc_commits);
    }

    // 7. Synthetic 2x parse regression on parent:500 cold must FAIL recalibrated parse-vs-render.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                const old_parse = s.parse_ms.?;
                const new_parse = old_parse * 2.0; // 0.2179 -> 0.4357 > limit 0.4209
                s.parse_ms = new_parse;
                s.timings_total_ms = s.timings_total_ms.? + (new_parse - old_parse);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_parse = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-parse-vs-render") and !ch.ok) failed_parse = true;
        }
        try std.testing.expect(failed_parse);
    }

    // 8. Pre-#1238 (#1211) render cost restoration (x1.3436 on parent:500 cold: 40.046 -> 53.806ms)
    // must FAIL both render-vs-parse and cold-render scaling (and still FAIL render-vs-parse when
    // 50p is also restored to pre-#1238 4.299ms).
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                const old_render = s.render_ms.?;
                const new_render = old_render * 1.3436; // 4.590 -> 6.167 > limit 5.8360; scaling 14.88x > 14.34x
                s.render_ms = new_render;
                s.timings_total_ms = s.timings_total_ms.? + (new_render - old_render);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_render_vs_parse = false;
        var failed_render_scaling = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-render-vs-parse") and !ch.ok) failed_render_vs_parse = true;
            if (std.mem.eql(u8, ch.id, "parent-cold-render-50-to-500") and !ch.ok) failed_render_scaling = true;
        }
        try std.testing.expect(failed_render_vs_parse);
        try std.testing.expect(failed_render_scaling);
    }
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and std.mem.eql(u8, s.profile, "parent") and std.mem.eql(u8, s.scenario, "cold")) {
                const old_render = s.render_ms.?;
                const new_render: f64 = if (s.pages == 50) 4.299 else old_render * 1.3436;
                s.render_ms = new_render;
                s.timings_total_ms = s.timings_total_ms.? + (new_render - old_render);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_render_vs_parse = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-render-vs-parse") and !ch.ok) failed_render_vs_parse = true;
        }
        try std.testing.expect(failed_render_vs_parse);
    }

    // 9. Synthetic 2x incremental-include stage_commit regressions (both 500p-only and uniform 50p+500p+full-nav)
    // and cold/cascade stage_commit fallback regressions must FAIL.
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = old_sc * 2.0; // 1.380 -> 2.761 > limit 2.1373; scaling 18.54x > 16.37x
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_inc_ratio = false;
        var failed_inc_scaling = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-include-stage-commit-vs-cold-render") and !ch.ok) failed_inc_ratio = true;
            if (std.mem.eql(u8, ch.id, "parent-include-stage-commit-50-to-500") and !ch.ok) failed_inc_scaling = true;
        }
        try std.testing.expect(failed_inc_ratio);
        try std.testing.expect(failed_inc_scaling);
    }
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = old_sc * 2.0;
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_parent_inc = false;
        var failed_fullnav_inc = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-include-stage-commit-vs-cold-render") and !ch.ok) failed_parent_inc = true;
            if (std.mem.eql(u8, ch.id, "full-nav-100-include-stage-commit-vs-cold-render") and !ch.ok) failed_fullnav_inc = true;
        }
        try std.testing.expect(failed_parent_inc);
        try std.testing.expect(failed_fullnav_inc);
    }
    {
        var reg = try makeCheckedInSyntheticReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and (std.mem.eql(u8, s.scenario, "cold") or std.mem.eql(u8, s.scenario, "incremental-cascade"))) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = 55.279; // per-file commit fallback
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        var failed_cold_sc = false;
        var failed_casc_sc = false;
        for (verdict.checks) |ch| {
            if (std.mem.eql(u8, ch.id, "parent-500-cold-stage-commit-vs-render") and !ch.ok) failed_cold_sc = true;
            if (std.mem.eql(u8, ch.id, "parent-500-cascade-stage-commit-vs-cold-render") and !ch.ok) failed_casc_sc = true;
        }
        try std.testing.expect(failed_cold_sc);
        try std.testing.expect(failed_casc_sc);
    }

    // 10. Deterministic #1238 counter regressions (direct_stage=false intra-stage temp+rename,
    // fresh-dir commit fallback, and cascade unchanged-page reuse loss) must FAIL with 0% host noise
    // across Azure EPYC, AWS Xeon, and default profiles alike.
    {
        for ([_]Report{
            try makeCheckedInSyntheticReport(a, base),
            try makeCheckedInAwsXeonReport(a, base),
        }) |base_rep| {
            var reg = base_rep;
            const sums = try a.dupe(ReportSummary, reg.summaries);
            for (sums) |*s| {
                if (s.pages == 500 and std.mem.eql(u8, s.scenario, "cold") and std.mem.eql(u8, s.metric, "stage_renames")) {
                    s.min = 503;
                    s.median = 503;
                    s.max = 503; // direct_stage = false (+500 intra-stage renames)
                } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include") and std.mem.eql(u8, s.metric, "stage_renames")) {
                    s.min = 1008;
                    s.median = 1008;
                    s.max = 1008;
                } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "staged_page_writes")) {
                    s.min = 500;
                    s.median = 500;
                    s.max = 500;
                } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "unchanged_page_reuses")) {
                    s.min = 0;
                    s.median = 0;
                    s.max = 0;
                } else if (s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade") and std.mem.eql(u8, s.metric, "stage_renames")) {
                    s.min = 508;
                    s.median = 508;
                    s.max = 508;
                }
            }
            reg.summaries = sums;
            const verdict = try evaluateGate(a, base, reg, .{});
            try std.testing.expect(!verdict.ok);
            try std.testing.expect(hasFailedCheck(verdict, "parent-500-cold-stage_renames"));
            try std.testing.expect(hasFailedCheck(verdict, "parent-500-incremental-include-stage_renames"));
            try std.testing.expect(hasFailedCheck(verdict, "parent-500-incremental-cascade-staged_page_writes"));
            try std.testing.expect(hasFailedCheck(verdict, "parent-500-incremental-cascade-unchanged_page_reuses"));
            try std.testing.expect(hasFailedCheck(verdict, "parent-500-incremental-cascade-stage_renames"));
        }
    }

    // 11. AWS Xeon 6975P-C regression probes (anchored to real runs 48213289188 & 48237914575):
    //   (a) Pre-#1238 AWS render/parse restoration (4.6446 / 4.6590 > linux-aws-xeon-6975p limit 4.5004),
    //       even with post-#1238 counters intact (isolating pure CPU/render timing regressions).
    //   (b) Pre-#1238 AWS cascade reuse timing restoration (cascade/cold render 0.7639 -> 0.9981 > 0.9314).
    //   (c) 2x AWS incremental-include stage_commit regression (0.4492 -> 0.8984 > 0.7238, and 500p scaling 19.4x > 16.05x).
    for ([_]f64{ 4.6446, 4.6590 }) |pre_aws_ratio| {
        var reg = try makeCheckedInAwsXeonReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                const old_r = s.render_ms.?;
                const new_r = s.parse_ms.? * pre_aws_ratio;
                s.render_ms = new_r;
                s.timings_total_ms = s.timings_total_ms.? + (new_r - old_r);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expectEqualStrings("linux-aws-xeon-6975p", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-cold-render-vs-parse"));
    }
    {
        var reg = try makeCheckedInAwsXeonReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-cascade")) {
                const old_r = s.render_ms.?;
                const new_r = 19.829 * 0.9981;
                s.render_ms = new_r;
                s.timings_total_ms = s.timings_total_ms.? + (new_r - old_r);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-cascade-render-vs-cold-render"));
    }
    {
        var reg = try makeCheckedInAwsXeonReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = old_sc * 2.0; // 0.4666 -> 0.9332 > limit 0.7238; 50->500 19.38x > 16.05x
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-include-stage-commit-vs-cold-render"));
        try std.testing.expect(hasFailedCheck(verdict, "parent-include-stage-commit-50-to-500"));
    }

    // 12. Azure EPYC 9V74 & Apple M4 per-runner regression probes (isolated per regression class):
    //   - Pre-#1238 EPYC 9V74 render restoration (5.4872 > 5.1351) and isolated 2x include stage_commit (min 5.11 > 3.88).
    //   - Pre-#1238 Apple M4 render restoration (5.10 > 4.44) and isolated 2x include stage_commit (min 2.54 > 1.96).
    {
        var reg = try makeCheckedInEpyc9v74StalledReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                const old_r = s.render_ms.?;
                const new_r = s.parse_ms.? * 5.4872;
                s.render_ms = new_r;
                s.timings_total_ms = s.timings_total_ms.? + (new_r - old_r);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expectEqualStrings("linux-azure-epyc-9v74", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-cold-render-vs-parse"));
    }
    {
        var reg = try makeCheckedInEpyc9v74StalledReport(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = old_sc * 2.0;
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expectEqualStrings("linux-azure-epyc-9v74", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-include-stage-commit-vs-cold-render"));
        try std.testing.expect(hasFailedCheck(verdict, "parent-include-stage-commit-50-to-500"));
    }
    {
        var reg = try makeCheckedInAppleM4Report(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "cold")) {
                const old_r = s.render_ms.?;
                const new_r = s.parse_ms.? * 5.10;
                s.render_ms = new_r;
                s.timings_total_ms = s.timings_total_ms.? + (new_r - old_r);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expectEqualStrings("darwin-apple-m4", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-cold-render-vs-parse"));
    }
    {
        var reg = try makeCheckedInAppleM4Report(a, base);
        const samples = try a.dupe(ReportSample, reg.samples);
        for (samples) |*s| {
            if (!s.warmup and s.pages == 500 and std.mem.eql(u8, s.scenario, "incremental-include")) {
                const old_sc = s.stage_commit_ms.?;
                const new_sc = old_sc * 2.0;
                s.stage_commit_ms = new_sc;
                s.timings_total_ms = s.timings_total_ms.? + (new_sc - old_sc);
            }
        }
        reg.samples = samples;
        const verdict = try evaluateGate(a, base, reg, .{});
        try std.testing.expectEqualStrings("darwin-apple-m4", verdict.runner_profile);
        try std.testing.expect(!verdict.ok);
        try std.testing.expect(hasFailedCheck(verdict, "parent-500-include-stage-commit-vs-cold-render"));
        try std.testing.expect(hasFailedCheck(verdict, "parent-include-stage-commit-50-to-500"));
    }
}
