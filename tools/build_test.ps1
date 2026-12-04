<#
.SYNOPSIS
    Build a Manta test binary and copy it to the test-engines folder.

.DESCRIPTION
    Wraps the normal `zig build` install step and drops the result in
    tools\test_engines\ with a provenance sidecar JSON next to it. This is the Zig counterpart of Rarog's
    tools/build_test.ps1 and exists for one reason: sprt.ps1 hard-fails on a
    COMPILER MISMATCH between the two sides of a match, and it can only see the
    compiler through this sidecar.

    Two flavours:

      Native (default): `zig build -Dnative` — codegen tuned for this exact
      host CPU. Use for local A/B testing where both sides are built the same
      way; do NOT distribute.

      Portable (-Portable): `zig build -Dportable` — the supported platform
      baseline, i.e. what actually ships. Use when the gate must reflect the
      released artifact.

    -Pgo adds `-Dpgo` to either flavour. Keep PGO consistent across BOTH sides
    of a match: a PGO/non-PGO pair measures the profile, not the change.

    -Tune exposes the tune-only search and clock parameter UCI surface for SPSA
    binaries. Defaults remain production-equivalent; ordinary builds do not
    advertise these options.

    By default the build is smoke-tested before the manifest is written: the
    freshly built binary runs `bench` and must report a positive node count, so
    a broken build fails here rather than 3 hours into an SPRT. `-BuildOnly`
    records compiler/source/build/binary provenance without launching the
    engine; use it when execution belongs to the maintainer.

.PARAMETER Suffix
    Short label for the output file: manta-<Suffix>.exe

.PARAMETER Portable
    Build the supported platform baseline instead of a host-native binary.

.PARAMETER Pgo
    Add -Dpgo (the measured PGO pipeline, when available).

.PARAMETER Tune
    Expose tune-only parameter registries for SPSA binaries.

.PARAMETER BenchDepth
    Depth for the verification bench. Default 6, the depth every recorded
    fingerprint names (plain `bench` searches to depth 13). Lower it for a quicker smoke test; the node count is only a
    fingerprint, so any depth is fine as long as it is recorded.

.PARAMETER TestEnginesDir
    Destination directory. Default: tools\test_engines

.PARAMETER SourceRoot
    Repository worktree to build. Default: the repository containing this
    script. This permits a frozen baseline worktree and candidate worktree to
    use the same checked builder.

.PARAMETER BuildOnly
    Build and write a hash-bound provenance manifest without launching the
    engine. The manifest explicitly records that bench verification was not
    run.

.EXAMPLE
    ./tools/build_test.ps1 -Suffix head

.EXAMPLE
    ./tools/build_test.ps1 -Suffix nullmove -Portable -Pgo
#>
param(
    [Parameter(Mandatory)][string]$Suffix,
    [switch]$Portable,
    [switch]$Pgo,
    [switch]$Tune,
    [switch]$BuildOnly,
    [int]$BenchDepth = 6,
    [string]$TestEnginesDir = "$PSScriptRoot\test_engines",
    [string]$SourceRoot = ""
)

$ErrorActionPreference = "Stop"
. (Join-Path $PSScriptRoot "harness_common.ps1")

if ($BenchDepth -lt 1) { throw "-BenchDepth must be positive." }

# Manta's bench holds the job until it completes, and both `quit` and EOF
# cancel it (docs/UCI.md §4.2). Piping "bench`nquit" therefore returns nothing.
# Feed `bench` and keep stdin OPEN until the total line arrives.
# Invoke-MantaBench now lives in harness_common.ps1, which this script already
# dot-sources above, so search_profile.ps1 drives the bench the same way.

# Every test binary gets a sidecar JSON next to it: git SHA + dirty flag,
# branch, zig version, and a bench fingerprint VERIFIED by running the binary
# just built. sprt.ps1 copies both engines' manifests into the result dir, so
# every result is permanently self-describing.
#
# LOCAL-ONLY BY DESIGN: manifests exist for development provenance.
# tools/test_engines/ and tools/results/ are gitignored, and no release
# workflow reads them.
function Write-EngineManifest {
    param(
        [Parameter(Mandatory)][string]$BinaryPath,
        [Parameter(Mandatory)][string]$Suffix,
        [Parameter(Mandatory)][string]$Flavor,
        [Parameter(Mandatory)][int]$Depth,
        [Parameter(Mandatory)][string]$RepositoryRoot,
        [Parameter(Mandatory)][string]$BuildCommand,
        [Parameter(Mandatory)][bool]$ContextualSpace,
        [Parameter(Mandatory)][bool]$ShelterDangerCoupling,
        [Parameter(Mandatory)][bool]$CorrectionHistory,
        [Parameter(Mandatory)][bool]$Tune,
        [Parameter(Mandatory)][bool]$RootConfidenceTime,
        [Parameter(Mandatory)][bool]$IntegratedTime,
        [Parameter(Mandatory)][bool]$StabilityAspiration,
        [Parameter(Mandatory)][bool]$LiveHistoryStaging,
        [Parameter(Mandatory)][bool]$NonrootCheckExtension,
        [Parameter(Mandatory)][bool]$MateWindows,
        [Parameter(Mandatory)][bool]$SelectiveCore,
        [Parameter(Mandatory)][bool]$SingularExclusionHorizon,
        [Parameter(Mandatory)][bool]$PvTableRefusal,
        [Parameter(Mandatory)][bool]$QsearchTacticalGeneration,
        [switch]$SkipBench
    )

    $sha    = (& git -C $RepositoryRoot rev-parse HEAD).Trim()
    $branch = (& git -C $RepositoryRoot rev-parse --abbrev-ref HEAD).Trim()
    $tree   = (& git -C $RepositoryRoot rev-parse 'HEAD^{tree}').Trim()
    $dirty  = [bool](& git -C $RepositoryRoot status --porcelain)
    $zig    = (zig version).Trim()
    $binary = Get-Item -LiteralPath $BinaryPath
    $binaryHash = (Get-FileHash -Algorithm SHA256 -LiteralPath $BinaryPath).Hash

    $benchLine = $null
    $nodes = $null
    if (-not $SkipBench) {
        Write-Host "Verifying bench fingerprint of $([IO.Path]::GetFileName($BinaryPath)) (depth $Depth) ..."
        $benchLine = Invoke-MantaBench -BinaryPath $BinaryPath -Depth $Depth
        if ($benchLine -notmatch 'Nodes searched\s*:\s*(?<nodes>\d+)') {
            throw "Could not parse a bench node count from '$benchLine' - refusing to write a manifest for an unverified engine."
        }
        $nodes = [int64]$Matches['nodes']
        if ($nodes -le 0) { throw "Bench reported $nodes nodes - broken binary." }
    }

    $manifest = [ordered]@{
        schema_version     = 9
        engine             = $binary.Name
        binary_sha256      = $binaryHash
        binary_size_bytes  = $binary.Length
        suffix             = $Suffix
        flavor             = $Flavor
        build_command       = $BuildCommand
        contextual_space   = $ContextualSpace
        shelter_danger_coupling = $ShelterDangerCoupling
        correction_history = $CorrectionHistory
        tune                = $Tune
        root_confidence_time = $RootConfidenceTime
        integrated_time     = $IntegratedTime
        stability_aspiration = $StabilityAspiration
        live_history_staging = $LiveHistoryStaging
        nonroot_check_extension = $NonrootCheckExtension
        mate_windows = $MateWindows
        selective_core = $SelectiveCore
        singular_exclusion_horizon = $SingularExclusionHorizon
        pv_table_refusal = $PvTableRefusal
        qsearch_tactical_generation = $QsearchTacticalGeneration
        search_spsa_bake    = $false
        git_sha            = $sha
        git_tree           = $tree
        git_branch         = $branch
        git_dirty          = $dirty
        zig                = $zig
        verification       = if ($SkipBench) { "build-only" } else { "bench" }
        bench_depth        = if ($SkipBench) { $null } else { $Depth }
        bench_nodes        = $nodes
        bench_line         = if ($benchLine) { $benchLine.Trim() } else { $null }
        built_utc          = (Get-Date).ToUniversalTime().ToString("yyyy-MM-ddTHH:mm:ssZ")
    }

    $manifestPath = [IO.Path]::ChangeExtension($BinaryPath, ".json")
    $manifest | ConvertTo-Json | Out-File -FilePath $manifestPath -Encoding utf8
    $verification = if ($SkipBench) { "build-only; engine not launched" } else { "bench $nodes" }
    Write-Host "Manifest: $manifestPath  ($verification$(if ($dirty) { ', DIRTY WORKING TREE' }))"
    if ($dirty) {
        Write-Host "WARNING: built from a DIRTY working tree - this binary is not reproducible from git_sha alone." -ForegroundColor Yellow
    }
}

$repoRoot = if ($SourceRoot) {
    (Resolve-Path -LiteralPath $SourceRoot).Path
} else {
    Split-Path -Parent $PSScriptRoot
}
if (-not (Test-Path -LiteralPath (Join-Path $repoRoot "build.zig") -PathType Leaf)) {
    throw "-SourceRoot is not a Manta worktree: $repoRoot"
}
Push-Location $repoRoot
try {
    $buildArgs = @("build")
    $buildArgs += if ($Portable) { "-Dportable" } else { "-Dnative" }
    if ($Pgo) { $buildArgs += "-Dpgo" }
    if ($Tune) { $buildArgs += "-Dtune=true" }
    $flavor = "$(if ($Portable) { 'portable' } else { 'native' })$(if ($Pgo) { '-pgo' } else { '' })$(if ($Tune) { '-tune' } else { '' })"

    Write-Host ""
    Write-Host "Building Manta ($flavor) - suffix: $Suffix"
    Write-Host "  zig $($buildArgs -join ' ')"
    Write-Host ""

    & zig @buildArgs
    if ($LASTEXITCODE -ne 0) { throw "zig build failed (exit $LASTEXITCODE)" }

    # The normal install step guarantees this path. The narrower custom `dist`
    # step installs only zig-out/dist, so selecting bin after it could reuse a
    # stale artifact from an earlier build.
    $builtBinary = Join-Path $repoRoot "zig-out\bin\manta.exe"
    if (-not (Test-Path -LiteralPath $builtBinary -PathType Leaf)) {
        throw "No zig-out/bin/manta.exe found - check the zig build output above."
    }

    if (-not (Test-Path $TestEnginesDir)) {
        New-Item -ItemType Directory -Path $TestEnginesDir | Out-Null
    }

    $dest = Join-Path $TestEnginesDir "manta-$Suffix.exe"
    Copy-Item -LiteralPath $builtBinary -Destination $dest -Force
    $buildCommand = "zig $($buildArgs -join ' ')"
    Write-EngineManifest -BinaryPath $dest -Suffix $Suffix -Flavor $flavor -Depth $BenchDepth `
        -RepositoryRoot $repoRoot -BuildCommand $buildCommand `
        -ContextualSpace ([bool]$ContextualSpace) `
        -ShelterDangerCoupling ([bool]$ShelterDangerCoupling) `
        -CorrectionHistory ([bool]$CorrectionHistory) -Tune ([bool]$Tune) `
        -RootConfidenceTime ([bool]$RootConfidenceTime) `
        -IntegratedTime $integratedTimeEnabled `
        -StabilityAspiration ([bool]$StabilityAspiration) `
        -LiveHistoryStaging $liveHistoryStagingEnabled `
        -NonrootCheckExtension $nonrootCheckExtensionEnabled `
        -MateWindows $mateWindowsEnabled `
        -SelectiveCore $selectiveCoreEnabled `
        -SingularExclusionHorizon ([bool]$SingularExclusionHorizon) `
        -PvTableRefusal $pvTableRefusalEnabled `
        -QsearchTacticalGeneration $qsearchTacticalGenerationEnabled -SkipBench:$BuildOnly
    Write-Host ""
    Write-Host "Done: $dest"
    Write-Host ""
} finally {
    Pop-Location
}
