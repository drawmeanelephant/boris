const std = @import("std");

/// Standalone maintainer tool that generates `src/unicode_caseless_tables.zig`
/// from pinned Unicode 17.0.0 UCD files (`CaseFolding.txt`, `UnicodeData.txt`).
/// Intentionally outside the root `build.zig` product build graph.
pub fn build(b: *std.Build) void {
    const target = b.standardTargetOptions(.{});
    const optimize = b.standardOptimizeOption(.{});

    const mod = b.createModule(.{
        .root_source_file = b.path("main.zig"),
        .target = target,
        .optimize = optimize,
    });
    const exe = b.addExecutable(.{
        .name = "boris-ucd-tablegen",
        .root_module = mod,
    });
    b.installArtifact(exe);

    const run_cmd = b.addRunArtifact(exe);
    run_cmd.step.dependOn(b.getInstallStep());
    run_cmd.addPassthruArgs();
    const run_step = b.step("run", "Generate src/unicode_caseless_tables.zig from pinned UCD 17.0.0 files");
    run_step.dependOn(&run_cmd.step);

    const unit_tests = b.addTest(.{ .root_module = mod });
    const run_unit_tests = b.addRunArtifact(unit_tests);
    const test_step = b.step("test", "Run ucd-tablegen unit tests");
    test_step.dependOn(&run_unit_tests.step);
}
