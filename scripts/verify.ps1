#requires -Version 7
<#
Runs the full local verification for sangue-kdl.

  pwsh -File scripts/verify.ps1
  pwsh -File scripts/verify.ps1 -SkipSuite
  pwsh -File scripts/verify.ps1 -SuiteDir C:\path\to\tests\test_cases

Steps: blood check, blood lint, blood test, build the CLI, run the official
KDL 2.0 compatibility suite (unless -SkipSuite), and run a short benchmark when
the reference benchmark file is available.
#>
param(
    [string]$Exe = ".\sangue-kdl.exe",
    [string]$SuiteDir = "",
    [switch]$SkipSuite,
    [switch]$SkipBench
)

$ErrorActionPreference = "Stop"
$root = Split-Path -Parent $PSScriptRoot
Push-Location $root
try {
    function Invoke-Gate {
        param([string]$Label, [string[]]$BloodArgs)
        Write-Host "== $Label"
        & blood @BloodArgs
        if ($LASTEXITCODE -ne 0) {
            throw "$Label failed (exit $LASTEXITCODE)"
        }
    }

    Invoke-Gate "check" @("check")
    Invoke-Gate "lint" @("lint")
    Invoke-Gate "test" @("test")
    Invoke-Gate "build" @("build", "sangue.kdl.cli.main", "-o", $Exe)

    if (-not $SkipSuite) {
        Write-Host "== official KDL compatibility suite"
        $suiteScript = Join-Path $PSScriptRoot "run-official-suite.ps1"
        if ($SuiteDir) {
            & pwsh -NoProfile -File $suiteScript -Exe $Exe -SuiteDir $SuiteDir
        } else {
            & pwsh -NoProfile -File $suiteScript -Exe $Exe
        }
        if ($LASTEXITCODE -ne 0) {
            throw "official KDL compatibility suite failed (exit $LASTEXITCODE)"
        }
    }

    if (-not $SkipBench) {
        $benchFile = Join-Path ([System.IO.Path]::GetTempPath()) "kdl-reference\tests\benchmarks\html-standard-compact.kdl"
        if (Test-Path -LiteralPath $benchFile) {
            Write-Host "== benchmark (html-standard-compact.kdl, 3 iterations)"
            & $Exe bench $benchFile 3
            if ($LASTEXITCODE -ne 0) {
                throw "benchmark failed (exit $LASTEXITCODE)"
            }
        } else {
            Write-Host "== benchmark skipped (reference benchmark file not found)"
        }
    }

    Write-Host "all verification steps passed"
} finally {
    Pop-Location
}
