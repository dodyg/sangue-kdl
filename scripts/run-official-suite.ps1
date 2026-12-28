#requires -Version 7
<#
Runs the official KDL 2.0 compatibility suite against a sangue-kdl executable.

  pwsh -File scripts/run-official-suite.ps1 -Exe ./sangue-kdl.exe

Checks:
  * every valid input (no _fail suffix) is run through "canonical <file>";
    exit 0 and stdout must equal expected_kdl/<name> byte-for-byte after
    normalizing the expected file's CRLF line endings to LF
  * every *_fail.kdl input must exit nonzero and print a diagnostic on stderr
#>
param(
    [Parameter(Mandatory = $true)]
    [string]$Exe,
    [string]$SuiteDir = (Join-Path ([System.IO.Path]::GetTempPath()) "kdl-reference\tests\test_cases")
)

$ErrorActionPreference = 'Stop'

if (-not (Test-Path -LiteralPath $Exe)) {
    Write-Error "executable not found: $Exe"
    exit 2
}
$ExePath = (Resolve-Path -LiteralPath $Exe).Path

if (Test-Path -LiteralPath (Join-Path $SuiteDir 'test_cases')) {
    $SuiteDir = Join-Path $SuiteDir 'test_cases'
}
$InputDir = Join-Path $SuiteDir 'input'
$ExpectedDir = Join-Path $SuiteDir 'expected_kdl'
if (-not (Test-Path -LiteralPath $InputDir) -or -not (Test-Path -LiteralPath $ExpectedDir)) {
    Write-Error "suite directory must contain input/ and expected_kdl/: $SuiteDir"
    exit 2
}

function Invoke-SangueKdl {
    param(
        [string[]]$Arguments,
        [string]$StandardInputFile = '',
        [int]$TimeoutMs = 60000
    )
    $psi = [System.Diagnostics.ProcessStartInfo]::new()
    $psi.FileName = $ExePath
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $hasStdin = -not [string]::IsNullOrEmpty($StandardInputFile)
    $psi.RedirectStandardInput = $hasStdin
    foreach ($a in $Arguments) { $psi.ArgumentList.Add($a) }
    $proc = [System.Diagnostics.Process]::new()
    $proc.StartInfo = $psi
    [void]$proc.Start()
    if ($hasStdin) {
        $inBytes = [System.IO.File]::ReadAllBytes($StandardInputFile)
        $proc.StandardInput.BaseStream.Write($inBytes, 0, $inBytes.Length)
        $proc.StandardInput.BaseStream.Close()
    }
    $outMs = [System.IO.MemoryStream]::new()
    $errMs = [System.IO.MemoryStream]::new()
    $tOut = $proc.StandardOutput.BaseStream.CopyToAsync($outMs)
    $tErr = $proc.StandardError.BaseStream.CopyToAsync($errMs)
    $timedOut = $false
    if (-not $proc.WaitForExit($TimeoutMs)) {
        $timedOut = $true
        try { $proc.Kill($true) } catch { }
    }
    try { [System.Threading.Tasks.Task]::WaitAll([System.Threading.Tasks.Task[]]@($tOut, $tErr)) } catch { }
    $result = [pscustomobject]@{
        ExitCode = if ($timedOut) { -1 } else { $proc.ExitCode }
        Stdout = $outMs.ToArray()
        Stderr = $errMs.ToArray()
        TimedOut = $timedOut
    }
    $proc.Dispose()
    return $result
}

function Format-BytesForDisplay {
    param([byte[]]$Bytes, [int]$Max = 160)
    if ($null -eq $Bytes) { return '<none>' }
    $sb = [System.Text.StringBuilder]::new()
    $limit = [Math]::Min($Bytes.Length, $Max)
    for ($i = 0; $i -lt $limit; $i++) {
        $b = $Bytes[$i]
        switch ($b) {
            10 { [void]$sb.Append('<LF>') }
            13 { [void]$sb.Append('<CR>') }
            9 { [void]$sb.Append('<TAB>') }
            default {
                if ($b -ge 32 -and $b -lt 127) { [void]$sb.Append([char]$b) }
                else { [void]$sb.Append(('\x{0:X2}' -f $b)) }
            }
        }
    }
    if ($Bytes.Length -gt $limit) { [void]$sb.Append("...($($Bytes.Length) bytes)") }
    return $sb.ToString()
}

function Show-TextDiff {
    param([byte[]]$Expected, [byte[]]$Actual)
    $enc = [System.Text.UTF8Encoding]::new($false, $false)
    $eLines = $enc.GetString($Expected).Split("`n")
    $aLines = $enc.GetString($Actual).Split("`n")
    $max = [Math]::Max($eLines.Length, $aLines.Length)
    $shown = 0
    $first = $true
    for ($i = 0; $i -lt $max; $i++) {
        $e = if ($i -lt $eLines.Length) { $eLines[$i] } else { '<missing>' }
        $a = if ($i -lt $aLines.Length) { $aLines[$i] } else { '<missing>' }
        if ($e -ne $a) {
            if ($first) {
                Write-Host "      first difference at line $($i + 1):"
                $first = $false
            }
            $eEsc = $e.Replace("`r", '<CR>').Replace("`t", '<TAB>')
            $aEsc = $a.Replace("`r", '<CR>').Replace("`t", '<TAB>')
            if ($eEsc.Length -gt 200) { $eEsc = $eEsc.Substring(0, 200) + '...' }
            if ($aEsc.Length -gt 200) { $aEsc = $aEsc.Substring(0, 200) + '...' }
            Write-Host "      line $($i + 1) expected: $eEsc"
            Write-Host "      line $($i + 1) actual:   $aEsc"
            $shown++
            if ($shown -ge 4) { Write-Host "      ..."; break }
        }
    }
}

function Normalize-ExpectedBytes {
    param([string]$Path)
    $raw = [System.IO.File]::ReadAllBytes($Path)
    $text = [System.Text.Encoding]::UTF8.GetString($raw)
    $text = $text.Replace("`r`n", "`n")
    return [System.Text.Encoding]::UTF8.GetBytes($text)
}

$inputs = Get-ChildItem -LiteralPath $InputDir -Filter '*.kdl' | Sort-Object Name
$valid = @($inputs | Where-Object { $_.Name -notlike '*_fail.kdl' })
$failing = @($inputs | Where-Object { $_.Name -like '*_fail.kdl' })

$validPass = 0
$validFail = 0
$failPass = 0
$failFail = 0
$failures = [System.Collections.Generic.List[string]]::new()

Write-Host "sangue-kdl official suite: $($valid.Count) valid, $($failing.Count) failing (suite: $SuiteDir)"
Write-Host "exe: $ExePath"

foreach ($f in $valid) {
    $expectedPath = Join-Path $ExpectedDir $f.Name
    if (-not (Test-Path -LiteralPath $expectedPath)) {
        $validFail++
        $failures.Add("$($f.Name): missing expected_kdl file")
        Write-Host "FAIL valid $($f.Name): missing expected_kdl"
        continue
    }
    $expected = Normalize-ExpectedBytes $expectedPath
    $r = Invoke-SangueKdl -Arguments @('canonical', $f.FullName)
    if ($r.TimedOut) {
        $validFail++
        $failures.Add("$($f.Name): timeout")
        Write-Host "FAIL valid $($f.Name): timed out"
        continue
    }
    if ($r.ExitCode -ne 0) {
        $validFail++
        $failures.Add("$($f.Name): exit $($r.ExitCode)")
        Write-Host "FAIL valid $($f.Name): exit $($r.ExitCode)"
        Write-Host "      stderr: $(Format-BytesForDisplay $r.Stderr)"
        continue
    }
    $same = ($r.Stdout.Length -eq $expected.Length)
    if ($same) {
        for ($i = 0; $i -lt $expected.Length; $i++) {
            if ($r.Stdout[$i] -ne $expected[$i]) { $same = $false; break }
        }
    }
    if ($same) {
        $validPass++
    } else {
        $validFail++
        $failures.Add("$($f.Name): canonical output differs")
        Write-Host "FAIL valid $($f.Name): canonical output differs (expected $($expected.Length) bytes, got $($r.Stdout.Length) bytes)"
        Write-Host "      expected: $(Format-BytesForDisplay $expected)"
        Write-Host "      actual:   $(Format-BytesForDisplay $r.Stdout)"
        Show-TextDiff -Expected $expected -Actual $r.Stdout
    }
}

foreach ($f in $failing) {
    $r = Invoke-SangueKdl -Arguments @('canonical', $f.FullName)
    if ($r.TimedOut) {
        $failFail++
        $failures.Add("$($f.Name): timeout")
        Write-Host "FAIL invalid $($f.Name): timed out"
        continue
    }
    if ($r.ExitCode -eq 0) {
        $failFail++
        $failures.Add("$($f.Name): accepted but should fail")
        Write-Host "FAIL invalid $($f.Name): exit 0 (expected nonzero); stdout: $(Format-BytesForDisplay $r.Stdout)"
        continue
    }
    if ($r.Stderr.Length -eq 0) {
        $failFail++
        $failures.Add("$($f.Name): nonzero exit but empty stderr")
        Write-Host "FAIL invalid $($f.Name): exit $($r.ExitCode) but no diagnostic on stderr"
        continue
    }
    $failPass++
}

# Stdin smoke tests: canonical and check through redirected stdin.
$stdinProbe = Join-Path $InputDir 'all_node_fields.kdl'
if (Test-Path -LiteralPath $stdinProbe) {
    $expected = Normalize-ExpectedBytes (Join-Path $ExpectedDir 'all_node_fields.kdl')
    $r = Invoke-SangueKdl -Arguments @('canonical') -StandardInputFile $stdinProbe
    $ok = ($r.ExitCode -eq 0 -and $r.Stdout.Length -eq $expected.Length)
    if ($ok) {
        for ($i = 0; $i -lt $expected.Length; $i++) {
            if ($r.Stdout[$i] -ne $expected[$i]) { $ok = $false; break }
        }
    }
    if ($ok) {
        Write-Host "ok stdin canonical (all_node_fields.kdl)"
    } else {
        $failures.Add("stdin canonical mismatch")
        Write-Host "FAIL stdin canonical: exit $($r.ExitCode); stderr: $(Format-BytesForDisplay $r.Stderr)"
    }
}
$stdinFail = Join-Path $InputDir 'bare_ident_numeric_fail.kdl'
if (Test-Path -LiteralPath $stdinFail) {
    $r = Invoke-SangueKdl -Arguments @('check') -StandardInputFile $stdinFail
    if ($r.ExitCode -ne 0 -and $r.Stderr.Length -gt 0) {
        Write-Host "ok stdin check rejects invalid input"
    } else {
        $failures.Add("stdin check should reject invalid input")
        Write-Host "FAIL stdin check on invalid input: exit $($r.ExitCode)"
    }
}

$total = $valid.Count + $failing.Count
$totalPass = $validPass + $failPass
Write-Host ""
Write-Host "valid: $validPass/$($valid.Count) passed, $validFail failed"
Write-Host "fail:  $failPass/$($failing.Count) rejected, $failFail missed"
Write-Host "total: $totalPass/$total"
if ($failures.Count -gt 0) {
    Write-Host ""
    Write-Host "failures:"
    foreach ($m in $failures) { Write-Host "  $m" }
    exit 1
}
exit 0
