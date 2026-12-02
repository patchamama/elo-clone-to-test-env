<#
.SYNOPSIS
  Runs one export or import. The request (JSON, with passwords) is read from standard input or from -RequestFile,
  so passwords never appear on the command line.
.EXAMPLE
  Get-Content export.json | powershell -NoProfile -File Invoke-CloneJob.ps1 -Action export
#>
param(
    [Parameter(Mandatory)][ValidateSet('export', 'import', 'verify', 'docker-install')][string]$Action,
    [string]$RequestFile,
    [string]$JobDir,
    # The web server writes the request to a file and lets the job delete it as soon as it is read.
    [switch]$DeleteRequest
)
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
Import-Module (Join-Path $PSScriptRoot 'lib\EloClone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\EloDocker.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\EloMachines.psm1') -Force

$utf8 = New-Object Text.UTF8Encoding $false
$logFile = if ($JobDir) { Join-Path $JobDir 'log.jsonl' } else { $null }
Set-CloneLogSink {
    param($entry)
    $line = $entry | ConvertTo-Json -Compress -Depth 6
    if ($logFile) { [IO.File]::AppendAllText($logFile, $line + "`n", $utf8) }
    Write-Host "[$($entry.time)] $($entry.level.ToUpper()) $($entry.message)"
}

$text = if ($RequestFile) { [IO.File]::ReadAllText($RequestFile) } else { [Console]::In.ReadToEnd() }
if ($RequestFile -and $DeleteRequest) { Remove-Item -LiteralPath $RequestFile -Force }
$request = $text | ConvertFrom-Json
if ($request.lang) { Set-CloneLanguage ([string]$request.lang) }
$outcome = [ordered]@{ ok = $false }
try {
    $outcome.result = switch ($Action) {
        'export' { Export-EloClone $request }
        'import' { Import-EloClone $request }
        'docker-install' { Install-EloDocker $request }
        'verify' {
            Write-CloneLog 'Comparando origen y test...'
            $r = Compare-EloSystems $request.source $request.target $request.options
            foreach ($c in $r.checks) { Write-CloneLog "$($c.name): $($c.detail)" $(switch ($c.state) { 'fail' { 'error' } 'warn' { 'warn' } default { 'info' } }) }
            Write-CloneProgress 100 $(if ($r.ok) { 'Verificación correcta' } else { 'Verificación terminada con diferencias' })
            Write-CloneLog $(if ($r.ok) { 'Verificación correcta' } else { 'La verificación encontró diferencias' }) $(if ($r.ok) { 'success' } else { 'error' })
            $r
        }
    }
    $outcome.ok = $true
} catch {
    $outcome.error = $_.Exception.Message
    Write-CloneLog $_.Exception.Message 'error'
}
if ($JobDir) { [IO.File]::WriteAllText((Join-Path $JobDir 'result.json'), ($outcome | ConvertTo-Json -Depth 12), $utf8) }
if (-not $outcome.ok) { exit 1 }
