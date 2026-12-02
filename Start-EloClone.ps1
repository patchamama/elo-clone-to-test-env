<#
.SYNOPSIS
  Local web interface of elo-clone-to-test (only reachable from this computer).
.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File Start-EloClone.ps1 -Port 8790
#>
param([int]$Port = 8790, [switch]$NoBrowser)
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot 'lib\EloClone.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\EloDocker.psm1') -Force
Import-Module (Join-Path $PSScriptRoot 'lib\EloMachines.psm1') -Force
$utf8 = New-Object Text.UTF8Encoding $false
$public = Join-Path $PSScriptRoot 'public'
$runtime = Join-Path $PSScriptRoot 'runtime'
$jobsDir = Join-Path $runtime 'jobs'
New-Item -ItemType Directory -Force -Path $jobsDir, (Join-Path $runtime 'packages') | Out-Null
$jobs = @{}
$allowedHosts = @("localhost:$Port", "127.0.0.1:$Port")
$types = @{ '.html' = 'text/html; charset=utf-8'; '.js' = 'text/javascript; charset=utf-8'; '.css' = 'text/css; charset=utf-8'; '.svg' = 'image/svg+xml'; '.json' = 'application/json; charset=utf-8' }

function Send($ctx, [int]$status, [string]$body, [string]$type = 'application/json; charset=utf-8') {
    $bytes = $utf8.GetBytes($body)
    $ctx.Response.StatusCode = $status
    $ctx.Response.ContentType = $type
    $ctx.Response.Headers['Cache-Control'] = 'no-store'
    $ctx.Response.Headers['X-Content-Type-Options'] = 'nosniff'
    $ctx.Response.ContentLength64 = $bytes.Length
    $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
    $ctx.Response.Close()
}
function SendJson($ctx, $value, [int]$status = 200) { Send $ctx $status ($value | ConvertTo-Json -Depth 12 -Compress) }

function Read-Body($ctx) {
    $reader = New-Object IO.StreamReader($ctx.Request.InputStream, $utf8)
    $text = $reader.ReadToEnd()
    if (-not $text) { return [pscustomobject]@{} }
    $text | ConvertFrom-Json
}

function Start-CloneJob([string]$Action, $Request) {
    $id = (Get-Date).ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 6)
    $dir = Join-Path $jobsDir $id
    New-Item -ItemType Directory -Path $dir | Out-Null
    $requestFile = Join-Path $dir 'request.json'
    [IO.File]::WriteAllText($requestFile, ($Request | ConvertTo-Json -Depth 12), $utf8)
    $psi = New-Object Diagnostics.ProcessStartInfo 'powershell.exe'
    $script = Join-Path $PSScriptRoot 'Invoke-CloneJob.ps1'
    $psi.Arguments = "-NoProfile -ExecutionPolicy Bypass -File `"$script`" -Action $Action -JobDir `"$dir`" -RequestFile `"$requestFile`" -DeleteRequest"
    $psi.UseShellExecute = $false
    $psi.CreateNoWindow = $true
    $jobs[$id] = @{ process = [Diagnostics.Process]::Start($psi); action = $Action; dir = $dir }
    $id
}

function Get-JobState([string]$Id, [int]$From) {
    $job = $jobs[$Id]
    if (-not $job) { throw 'Trabajo desconocido' }
    $lines = @()
    $log = Join-Path $job.dir 'log.jsonl'
    if (Test-Path -LiteralPath $log) {
        $all = @([IO.File]::ReadAllLines($log, $utf8))
        if ($From -lt $all.Count) { $lines = @($all[$From..($all.Count - 1)] | ForEach-Object { $_ | ConvertFrom-Json }) }
    }
    $state = [ordered]@{ id = $Id; action = $job.action; lines = $lines; next = $From + $lines.Count; done = $job.process.HasExited }
    if ($state.done) {
        $resultFile = Join-Path $job.dir 'result.json'
        if (Test-Path -LiteralPath $resultFile) {
            $r = [IO.File]::ReadAllText($resultFile, $utf8) | ConvertFrom-Json
            $state.ok = $r.ok; $state.result = $r.result; $state.error = $r.error
        } else { $state.ok = $false; $state.error = "El proceso terminó con código $($job.process.ExitCode)" }
    }
    $state
}

function Find-Packages([string]$Dir) {
    if (-not (Test-Path -LiteralPath $Dir)) { throw "No existe la carpeta '$Dir'" }
    $found = @()
    foreach ($item in Get-ChildItem -LiteralPath $Dir | Where-Object { $_.Name -match '\.elotest(\.zip)?$' } | Sort-Object LastWriteTime -Descending) {
        $entry = [ordered]@{ path = $item.FullName; name = $item.Name; zip = ($item.Name -match '\.zip$'); modified = $item.LastWriteTime.ToString('yyyy-MM-dd HH:mm') }
        if (-not $entry.zip) {
            try { $m = [IO.File]::ReadAllText((Join-Path $item.FullName 'manifest.json'), $utf8) | ConvertFrom-Json; $entry.repository = $m.source.repository; $entry.created = $m.created; $entry.files = $m.files.count }
            catch { $entry.error = 'sin manifest.json válido' }
        } else { $entry.bytes = $item.Length }
        $found += $entry
    }
    $found
}

function Handle-Api($ctx, [string]$path) {
    $req = $ctx.Request
    if ($req.HttpMethod -eq 'GET' -and $path -eq '/api/defaults') {
        return SendJson $ctx ([ordered]@{ computer = $env:COMPUTERNAME; eloRoot = $(if (Test-Path 'C:\ELO\config') { 'C:\ELO' } else { '' }); outputDir = (Join-Path $runtime 'packages'); postgresBin = (Find-PostgresBin '') })
    }
    if ($req.HttpMethod -eq 'GET' -and $path -match '^/api/jobs/([\w-]+)$') {
        $from = 0; [void][int]::TryParse($req.QueryString['from'], [ref]$from)
        return SendJson $ctx (Get-JobState $Matches[1] $from)
    }
    if ($req.HttpMethod -ne 'POST') { return SendJson $ctx @{ error = 'Método no permitido' } 405 }
    # Only this page may call the API: a cross-site form cannot set this header without a preflight.
    if ($req.Headers['X-EloClone'] -ne '1' -or $req.ContentType -notmatch '^application/json') { return SendJson $ctx @{ error = 'Petición rechazada' } 403 }
    $body = Read-Body $ctx
    switch -Regex ($path) {
        '^/api/detect$' { return SendJson $ctx (Get-EloInstallation ([string]$body.eloRoot)) }
        '^/api/db/test$' { return SendJson $ctx (Test-CloneDb (New-CloneDb $body)) }
        '^/api/source/analyze$' {
            $db = New-CloneDb $body.source
            return SendJson $ctx (Get-SourceAnalysis $db ([string]$body.repositoryDb) ([string]$body.accessManagerDb) @($body.roots | Where-Object { $_ }))
        }
        '^/api/packages$' { return SendJson $ctx @{ packages = @(Find-Packages ([string]$body.dir)) } }
        '^/api/package/open$' { return SendJson $ctx (Open-ClonePackage ([string]$body.path)) }
        '^/api/history$' {
            $db = New-CloneDb $body.db
            return SendJson $ctx (Get-ChangeHistory $db ([string]$body.repositoryDb) ([string]$body.accessManagerDb) @($body.extensions) @($body.roots | Where-Object { $_ }) ([int]$body.limit) ([string]$body.scope))
        }
        '^/api/verify$' { return SendJson $ctx @{ job = (Start-CloneJob 'verify' $body) } }
        '^/api/docker/presets$' {
            $list = @(Get-EloDockerPresets | ForEach-Object { [ordered]@{ id = $_.id; version = $_.version; label = $_.label; server = $_.server; search = $_.search; cached = $_.cached; images = $_.images; license = $_.license } })
            return SendJson $ctx @{ presets = $list; instances = @(Get-EloDockerInstances); settings = (Get-CloneSettings) }
        }
        '^/api/settings$' {
            if ($body.PSObject.Properties.Count) { return SendJson $ctx (Set-CloneSettings $body) }
            return SendJson $ctx (Get-CloneSettings)
        }
        '^/api/machines$' { return SendJson $ctx (Get-EloMachines) }
        '^/api/machines/state$' {
            Set-EloMachineState ([string]$body.type) ([string]$body.name) ([string]$body.action)
            return SendJson $ctx (Get-EloMachines)
        }
        '^/api/machines/resolve$' { return SendJson $ctx (Resolve-EloMachine $body) }
        '^/api/docker/remove$' {
            Remove-EloDockerInstance ([string]$body.instance)
            return SendJson $ctx @{ removed = $true }
        }
        '^/api/docker/install$' { return SendJson $ctx @{ job = (Start-CloneJob 'docker-install' $body) } }
        '^/api/docker/state$' {
            Set-EloDockerState ([string]$body.instance) ([string]$body.action) @($body.services | Where-Object { $_ })
            return SendJson $ctx (Get-EloDockerInfo ([string]$body.instance))
        }
        '^/api/docker/target$' {
            # Fills the import tab: the database password of the instance stays on this computer.
            $info = Get-EloDockerInfo ([string]$body.instance)
            $info.target.password = Get-EloDockerSecret ([string]$body.instance) 'DATABASE_PASSWORD'
            return SendJson $ctx $info
        }
        '^/api/export$' { return SendJson $ctx @{ job = (Start-CloneJob 'export' $body) } }
        '^/api/import$' { return SendJson $ctx @{ job = (Start-CloneJob 'import' $body) } }
        '^/api/jobs/([\w-]+)/cancel$' {
            $job = $jobs[$Matches[1]]
            if ($job -and -not $job.process.HasExited) { $job.process.Kill() }
            return SendJson $ctx @{ cancelled = $true }
        }
    }
    SendJson $ctx @{ error = 'No encontrado' } 404
}

$listener = New-Object Net.HttpListener
$listener.Prefixes.Add("http://localhost:$Port/")
$listener.Start()
$url = "http://localhost:$Port/"
Write-Host "elo-clone-to-test: $url  (Ctrl+C para salir)"
if (-not $NoBrowser) { Start-Process $url }
try {
    while ($listener.IsListening) {
        $ctx = $listener.GetContext()
        try {
            if ($allowedHosts -notcontains $ctx.Request.Headers['Host']) { Send $ctx 403 'Forbidden' 'text/plain'; continue }
            $path = $ctx.Request.Url.AbsolutePath
            if ($path.StartsWith('/api/')) { Handle-Api $ctx $path; continue }
            if ($path -eq '/') { $path = '/index.html' }
            $file = [IO.Path]::GetFullPath((Join-Path $public $path.TrimStart('/')))
            if (-not $file.StartsWith($public + '\', [StringComparison]::OrdinalIgnoreCase) -or -not (Test-Path -LiteralPath $file -PathType Leaf)) { Send $ctx 404 'Not found' 'text/plain'; continue }
            $type = $types[[IO.Path]::GetExtension($file)]
            if (-not $type) { $type = 'application/octet-stream' }
            $bytes = [IO.File]::ReadAllBytes($file)
            $ctx.Response.ContentType = $type
            $ctx.Response.Headers['Content-Security-Policy'] = "default-src 'self'; style-src 'self'; script-src 'self'; img-src 'self' data:"
            $ctx.Response.ContentLength64 = $bytes.Length
            $ctx.Response.OutputStream.Write($bytes, 0, $bytes.Length)
            $ctx.Response.Close()
        } catch {
            try { SendJson $ctx @{ error = $_.Exception.Message } 400 } catch { }
        }
    }
} finally { $listener.Stop() }
