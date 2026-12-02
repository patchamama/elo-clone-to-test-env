# ELO in Docker as a test target, built on github.com/patchamama/elo-stack-installer (its docker-compose.yml is used
# unchanged; an override sets one image tag per service, the host ports and a local PostgreSQL port for the import).
# Images come from registry.elo.com and need an ELO partner/customer login; ELO 25 needs its .pk key, 21/23 a license text.
$ErrorActionPreference = 'Stop'
$script:Root = Split-Path $PSScriptRoot
$script:Utf8 = New-Object Text.UTF8Encoding $false
$script:InstallerRepo = 'https://github.com/patchamama/elo-stack-installer.git'

# Image tags per ELO line, from the registry inventory of elo-stack-installer (elo-docker-list.md).
# 25 is the line that installer tested; 21 and 23 mix tags because their images were released at different times.
$script:Presets = [ordered]@{
    '25' = @{ server = 'v25-0.30.1'; 'ix-setup' = 'v25-0.30.1'; 'ix-import' = 'v25-0.30.1'; as = 'v25-0.30.1'; flows = 'v25-0.30.1'; 'flows-worker' = 'v25-0.30.1'; tr2 = 'v25-0.30.1'; search = 'v25-0.7'; license = 'pk' }
    '23' = @{ server = 'v23-0.34'; 'ix-setup' = 'v23-0.34'; 'ix-import' = 'v23-0.34'; as = 'v23-0.29'; flows = 'v23-0.29'; 'flows-worker' = 'v23-0.29'; tr2 = 'v23-0.30'; search = 'v23-0.22'; license = 'text' }
    '21' = @{ server = 'v21-4.4'; 'ix-setup' = 'v21-4.4'; 'ix-import' = 'v21-4.4'; as = 'v21-4.1'; flows = 'v21-4.1'; 'flows-worker' = 'v21-4.2'; tr2 = 'v21-4.2'; search = 'v21-4.5'; license = 'text' }
}

# ---------------------------------------------------------------------------------------------- image cache
# Same layout as elo-stack-installer's backup/ folder: <registry~path@tag>.tar plus manifest-<eloTag>.json, so
# both tools share one cache. The folder is a setting of this app (runtime/settings.json).
$script:SettingsFile = Join-Path $script:Root 'runtime\settings.json'

function Get-CloneSettings {
    $s = [ordered]@{ imageCacheDir = '' }
    if (Test-Path -LiteralPath $script:SettingsFile) {
        try { $o = [IO.File]::ReadAllText($script:SettingsFile) | ConvertFrom-Json; foreach ($p in $o.PSObject.Properties) { $s[$p.Name] = $p.Value } } catch { }
    }
    if (-not $s.imageCacheDir) {
        $s.imageCacheDir = if (Test-Path -LiteralPath 'C:\ollama-ssl\elo-stack-installer\backup') { 'C:\ollama-ssl\elo-stack-installer\backup' } else { Join-Path $script:Root 'runtime\images' }
    }
    $s
}

function Set-CloneSettings($Values) {
    $s = Get-CloneSettings
    foreach ($p in $Values.PSObject.Properties) { if ($s.Contains($p.Name)) { $s[$p.Name] = [string]$p.Value } }
    if ($s.imageCacheDir -and -not (Test-Path -LiteralPath $s.imageCacheDir)) { New-Item -ItemType Directory -Force -Path $s.imageCacheDir | Out-Null }
    New-Item -ItemType Directory -Force -Path (Split-Path $script:SettingsFile) | Out-Null
    [IO.File]::WriteAllText($script:SettingsFile, ($s | ConvertTo-Json), $script:Utf8)
    $s
}

function Get-CacheFileName([string]$Image) { ($Image -replace '/', '~' -replace ':', '@') + '.tar' }

# Versions saved by elo-stack-installer ("elo.sh cache") with the exact image of every service.
function Get-CachedVersions([string]$CacheDir) {
    if (-not $CacheDir -or -not (Test-Path -LiteralPath $CacheDir)) { return @() }
    @(Get-ChildItem -LiteralPath $CacheDir -Filter 'manifest-*.json' | ForEach-Object {
        try {
            $m = [IO.File]::ReadAllText($_.FullName) | ConvertFrom-Json
            $tags = @{}
            foreach ($i in @($m.images)) { if ([string]$i.ref -match '/eck-services/([a-z0-9-]+):(.+)$') { $tags[$Matches[1]] = $Matches[2] } }
            $present = @($m.images | Where-Object { Test-Path -LiteralPath (Join-Path $CacheDir $_.file) }).Count
            if ($tags.server -and [string]$m.eloTag -match '^v(\d+)-') {
                [ordered]@{ id = "cache:$($m.eloTag)"; line = $Matches[1]; eloTag = [string]$m.eloTag; tags = $tags; cached = $present; images = @($m.images).Count }
            }
        } catch { }
    } | Where-Object { $_ })
}

# Built-in versions plus those of the image cache; a cached version is preferred for its line.
function Resolve-EloPreset($Request) {
    $id = if ($Request.preset) { [string]$Request.preset } else { [string]$Request.version }
    $p = Get-EloDockerPresets | Where-Object { $_.id -eq $id } | Select-Object -First 1
    if (-not $p) { throw "VersiÃ³n de ELO no disponible: $id (25, 23, 21 o una versiÃ³n de la cachÃ©)" }
    $p
}

function Get-EloDockerPresets([string]$CacheDir = (Get-CloneSettings).imageCacheDir) {
    $list = @()
    foreach ($v in Get-CachedVersions $CacheDir) {
        $t = $v.tags
        $list += [ordered]@{ id = $v.id; version = $v.line; label = "ELO $($v.line) · $($v.eloTag) · caché $($v.cached)/$($v.images)"; server = $t.server; search = $t.search; cached = $v.cached; images = $v.images
            tags = [ordered]@{ server = $t.server; 'ix-setup' = $t.'ix-setup'; 'ix-import' = $t.'ix-import'; as = $t.as; flows = $t.flows; 'flows-worker' = $t.'flows-worker'; tr2 = $t.tr2; search = $t.search }
            license = $(if ([int]$v.line -ge 25) { 'pk' } else { 'text' }) }
    }
    foreach ($k in $script:Presets.Keys) {
        $p = $script:Presets[$k]
        $tags = [ordered]@{}; foreach ($s in 'server', 'ix-setup', 'ix-import', 'as', 'flows', 'flows-worker', 'tr2', 'search') { $tags[$s] = $p[$s] }
        $cached = 0
        if ($CacheDir -and (Test-Path -LiteralPath $CacheDir)) {
            foreach ($s in $tags.Keys) { if (Test-Path -LiteralPath (Join-Path $CacheDir (Get-CacheFileName "registry.elo.com/eck-services/${s}:$($tags[$s])"))) { $cached++ } }
        }
        $where = if ($cached -eq $tags.Count) { "caché $cached/$($tags.Count)" } elseif ($cached) { "caché $cached/$($tags.Count), resto del registro" } else { 'registro' }
        $list += [ordered]@{ id = $k; version = $k; label = "ELO $k · $($p.server) · $where"; server = $p.server; search = $p.search; cached = $cached; images = $tags.Count; tags = $tags; license = $p.license }
    }
    $list
}

function Write-DockerLog([string]$Message, [string]$Level = 'info') {
    if (Get-Command Write-CloneLog -ErrorAction SilentlyContinue) { Write-CloneLog $Message $Level } else { Write-Host "$Level $Message" }
}

function Write-DockerProgress([double]$Percent, [string]$Task) {
    if (Get-Command Write-CloneProgress -ErrorAction SilentlyContinue) { Write-CloneProgress $Percent $Task }
}

function Invoke-Docker([string[]]$Arguments, [hashtable]$Environment = @{}, [string]$StdIn = $null, [switch]$AllowFailure) {
    $psi = New-Object Diagnostics.ProcessStartInfo 'docker'
    $psi.Arguments = (@($Arguments) | ForEach-Object { ConvertTo-ArgString $_ }) -join ' '
    $psi.UseShellExecute = $false; $psi.CreateNoWindow = $true
    $psi.RedirectStandardOutput = $true; $psi.RedirectStandardError = $true; $psi.RedirectStandardInput = $true
    $psi.StandardOutputEncoding = $script:Utf8; $psi.StandardErrorEncoding = $script:Utf8
    foreach ($k in $Environment.Keys) { $psi.EnvironmentVariables[$k] = [string]$Environment[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync(); $err = $p.StandardError.ReadToEndAsync()
    if ($StdIn) { $p.StandardInput.Write($StdIn) }
    $p.StandardInput.Close()
    $p.WaitForExit()
    $r = [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $out.Result; Err = $err.Result }
    if ($r.ExitCode -ne 0 -and -not $AllowFailure) { throw "docker $($Arguments[0..1] -join ' '): $(($r.Err + $r.Out).Trim() | Select-Object -First 1)" }
    $r
}

function Assert-InstanceName([string]$Name) {
    if ($Name -notmatch '^elo[a-z0-9]{0,20}$') { throw "El nombre de instancia debe empezar por 'elo' (letras minúsculas y cifras): '$Name'" }
    $Name
}

function Get-InstanceDir([string]$Instance) { Join-Path $script:Root "runtime\docker\$(Assert-InstanceName $Instance)" }

function Get-EloStackInstaller {
    $dir = Join-Path $script:Root 'runtime\elo-stack-installer'
    if (Test-Path -LiteralPath (Join-Path $dir 'docker-compose.yml')) {
        $r = Invoke-NativeTool 'git' @('-C', $dir, 'pull', '--ff-only', '-q')
        if ($r.ExitCode -ne 0) { Write-DockerLog "No se pudo actualizar elo-stack-installer; se usa la copia local: $($r.Err.Trim())" 'warn' }
    } else {
        Write-DockerLog "Descargando $script:InstallerRepo..."
        $r = Invoke-NativeTool 'git' @('clone', '--depth', '1', '-q', $script:InstallerRepo, $dir)
        if ($r.ExitCode -ne 0) { throw "git clone falló: $($r.Err.Trim())" }
    }
    $dir
}

function New-RandomSecret([int]$Length = 16) {
    $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'.ToCharArray()
    $bytes = New-Object byte[] $Length
    $rng = [Security.Cryptography.RandomNumberGenerator]::Create(); $rng.GetBytes($bytes)
    -join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] })
}

function Read-EnvFile([string]$Path) {
    $h = [ordered]@{}
    if (Test-Path -LiteralPath $Path) {
        foreach ($line in [IO.File]::ReadAllLines($Path)) { if ($line -match '^([A-Z_][A-Z0-9_]*)=(.*)$') { $h[$Matches[1]] = $Matches[2] } }
    }
    $h
}

# Writes .env (secrets generated once and kept) and docker-compose.override.yml for one instance.
function New-EloDockerConfig($Request) {
    $instance = Assert-InstanceName ([string]$Request.instance)
    $p = Resolve-EloPreset $Request
    $version = [string]$p.version
    $preset = $p.tags
    $repo = [string]$Request.repository
    if ($repo -notmatch '^[A-Za-z][A-Za-z0-9_-]{0,40}$') { throw "Nombre de repositorio no válido: '$repo'" }
    $offset = [int]$Request.portOffset
    $dir = Get-InstanceDir $instance
    New-Item -ItemType Directory -Force -Path $dir | Out-Null
    $envFile = Join-Path $dir '.env'
    $old = Read-EnvFile $envFile
    $keep = { param($k, $default) if ($old.Contains($k) -and $old[$k]) { $old[$k] } else { $default } }
    $service = & $keep 'AUTH_SERVICE_PASSWORD' (New-RandomSecret)
    Initialize-BCrypt
    # iSearch checks the service password against a bcrypt hash; "$" is doubled for compose interpolation.
    $bcrypt = & $keep 'AUTH_SERVICE_PASSWORD_BCRYPT' (([EloBCrypt]::NewHash($service, 4) -replace '^\$2a\$', '$2y$').Replace('$', '$$'))
    $ports = [ordered]@{ PORT_SERVER = 9090; PORT_AS = 9060; PORT_FLOWS = 9010; PORT_SEARCH = 9200; PORT_SEARCH_T = 9204; PORT_PGADMIN = 5050; PORT_POSTGRES = 5432 }
    $env = [ordered]@{ ELO_INSTANCE = $instance }
    foreach ($k in $ports.Keys) { $env[$k] = [string]($ports[$k] + $offset) }
    $env.ELO_TAG = $preset.server; $env.ELO_SEARCH_TAG = $preset.search
    $env.REPO = $repo; $env.REPO_LANGUAGE = $(if ($Request.language) { [string]$Request.language } else { 'de' }); $env.ELO_DISPLAY_NAME = $repo
    $env.ELO_LICENSE_TYPE = '0'
    $env.COMPOSE_PROFILES = $(if ($Request.profiles) { [string]$Request.profiles } else { 'as,flows' })
    $env.AUTH_ADMIN_USERNAME = 'Administrator'
    $env.AUTH_ADMIN_PASSWORD = & $keep 'AUTH_ADMIN_PASSWORD' $(if ($Request.adminPassword) { [string]$Request.adminPassword } else { 'elo' })
    $env.AUTH_SERVICE_USERNAME = 'ELO Service'
    $env.AUTH_SERVICE_PASSWORD = $service
    $env.AUTH_SERVICE_PASSWORD_BCRYPT = $bcrypt
    $env.DATABASE_USERNAME = 'elodb'
    $env.DATABASE_PASSWORD = & $keep 'DATABASE_PASSWORD' (New-RandomSecret)
    foreach ($k in 'KEYSTORE_PASSWORD', 'AUTH_TOMCAT_PASSWORD', 'AUTH_KARAF_PASSWORD') { $env[$k] = & $keep $k (New-RandomSecret) }
    $env.IX_URL_PUBLIC = "http://localhost:$($env.PORT_SERVER)/$repo/ix"
    $env.ELO_VERSION_LINE = $version
    $env.ELO_PRESET = [string]$p.id
    [IO.File]::WriteAllText($envFile, ((@($env.Keys | ForEach-Object { "$_=$($env[$_])" }) -join "`n") + "`n"), $script:Utf8)

    $img = { param($n) "registry.elo.com/eck-services/${n}:$($preset[$n])" }
    $override = @"
# Generated by elo-clone-to-test: one tag per service (ELO $version) and PostgreSQL on 127.0.0.1 for the import.
services:
  server: { image: $(& $img 'server') }
  ix-setup: { image: $(& $img 'ix-setup') }
  ix-import: { image: $(& $img 'ix-import') }
  as: { image: $(& $img 'as') }
  flows: { image: $(& $img 'flows') }
  flows-worker: { image: $(& $img 'flows-worker') }
  tr2: { image: $(& $img 'tr2') }
  search: { image: registry.elo.com/eck-services/search:$($preset.search) }
  postgres:
    ports: ["127.0.0.1:$($env.PORT_POSTGRES):5432"]
"@
    [IO.File]::WriteAllText((Join-Path $dir 'docker-compose.override.yml'), $override, $script:Utf8)
    [ordered]@{ dir = $dir; env = $env }
}

function Get-ComposeArgs([string]$Instance) {
    $dir = Get-InstanceDir $Instance
    $installer = Join-Path $script:Root 'runtime\elo-stack-installer'
    @('compose', '-p', $Instance, '--env-file', (Join-Path $dir '.env'), '-f', (Join-Path $installer 'docker-compose.yml'), '-f', (Join-Path $dir 'docker-compose.override.yml'))
}

function Get-ComposeEnvironment([string]$LicenseFile) {
    $lic = 'none'
    if ($LicenseFile) {
        if (-not (Test-Path -LiteralPath $LicenseFile)) { throw "No existe la licencia '$LicenseFile'" }
        $lic = [IO.File]::ReadAllText($LicenseFile).Replace("`r", '')
    }
    @{ ELO_LIC = $lic }
}

# What docker and crane do: ask the token service for a pull token. Valid credentials get "pull" in the token;
# rejected ones get an anonymous token without actions. (The Harbor user API answers 401 to a CLI secret even
# when pulling with it works, so it is not a usable test.)
function Test-RegistrySecret([string]$User, [string]$Secret) {
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $auth = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${User}:$Secret"))
    try {
        $t = Invoke-RestMethod -Uri 'https://registry.elo.com/service/token?service=harbor-registry&scope=repository:eck-services/server:pull' -Headers @{ Authorization = $auth } -TimeoutSec 30
        $p = $t.token.Split('.')[1]; $p += '=' * ((4 - $p.Length % 4) % 4)
        $claims = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($p.Replace('-', '+').Replace('_', '/'))) | ConvertFrom-Json
        @($claims.access | ForEach-Object { $_.actions }) -contains 'pull'
    } catch { $false }
}

# The CLI secret of an OIDC user in Harbor can stop working (expired token, or replaced from another session).
# With the ELO account password in the credentials file this logs in like the registry web page (auth.elo.com),
# reads the current secret and, if that one is not accepted either, sets a new one and stores it in the file.
function Update-RegistrySecret([string]$Path) {
    $c = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    if (-not $c.password) { throw 'El CLI secret del registro ya no es válido y el archivo de credenciales no tiene la contraseña para renovarlo' }
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $r = Invoke-WebRequest -UseBasicParsing -Uri 'https://registry.elo.com/c/oidc/login' -SessionVariable s -MaximumRedirection 10 -TimeoutSec 60
    $action = [Net.WebUtility]::HtmlDecode([regex]::Match($r.Content, '<form[^>]*action="([^"]+)"').Groups[1].Value)
    if (-not $action) { throw 'No se encontró el formulario de login de auth.elo.com' }
    Invoke-WebRequest -UseBasicParsing -Uri $action -Method Post -WebSession $s -Body @{ username = [string]$c.username; password = [string]$c.password; credentialId = '' } -MaximumRedirection 10 -TimeoutSec 60 | Out-Null
    $cur = Invoke-WebRequest -UseBasicParsing -Uri 'https://registry.elo.com/api/v2.0/users/current' -WebSession $s -TimeoutSec 30
    $me = $cur.Content | ConvertFrom-Json
    if (-not $me.username) { throw 'El login OIDC en registry.elo.com falló: revisa usuario y contraseña' }
    $secret = [string]$me.oidc_user_meta.secret
    if (-not (Test-RegistrySecret $me.username $secret)) {
        $chars = 'ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz23456789'.ToCharArray()
        $bytes = New-Object byte[] 29; [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $secret = 'Ae7' + (-join ($bytes | ForEach-Object { $chars[$_ % $chars.Length] }))
        Invoke-WebRequest -UseBasicParsing -Uri "https://registry.elo.com/api/v2.0/users/$($me.user_id)/cli_secret" -Method Put -WebSession $s -Headers @{ 'X-Harbor-CSRF-Token' = $cur.Headers['X-Harbor-Csrf-Token'] } -ContentType 'application/json' -Body (@{ secret = $secret } | ConvertTo-Json) -TimeoutSec 30 | Out-Null
        # Stored at once: the old one no longer works, whatever happens next.
        $c | Add-Member -NotePropertyName 'cli-secret' -NotePropertyValue $secret -Force
        [IO.File]::WriteAllText($Path, ($c | ConvertTo-Json), $script:Utf8)
        Write-DockerLog 'CLI secret del registro regenerado y guardado; esperando a que el registro lo acepte...' 'warn'
        # Harbor needs a little while before a new secret is accepted.
        $sw = [Diagnostics.Stopwatch]::StartNew()
        while (-not (Test-RegistrySecret $me.username $secret)) {
            if ($sw.Elapsed.TotalSeconds -gt 600) { throw 'El registro no acepta el CLI secret nuevo tras 10 minutos' }
            Start-Sleep -Seconds 20
        }
    }
    if ($secret -ne [string]$c.'cli-secret') {
        $c | Add-Member -NotePropertyName 'cli-secret' -NotePropertyValue $secret -Force
        [IO.File]::WriteAllText($Path, ($c | ConvertTo-Json), $script:Utf8)
        Write-DockerLog 'CLI secret actualizado en el archivo de credenciales'
    }
    @{ user = [string]$me.username; secret = $secret }
}

function Read-RegistryCredentials([string]$Path) {
    if (-not $Path -or -not (Test-Path -LiteralPath $Path)) { throw 'Indica el archivo de credenciales del registro (.elo-credentials.json con username y cli-secret)' }
    $c = [IO.File]::ReadAllText($Path) | ConvertFrom-Json
    $secret = if ($c.'cli-secret') { [string]$c.'cli-secret' } else { [string]$c.password }
    if (-not $c.username -or -not $secret) { throw 'El archivo de credenciales no tiene username y cli-secret' }
    @{ user = [string]$c.username; secret = $secret }
}

# Fallback when the Docker daemon refuses "docker login" although the registry accepts the same credentials
# (seen with Docker Desktop 29): crane (go-containerregistry) pulls the image into a tarball, "docker load" imports it.
# The credentials reach the container only as environment variables.
function Save-ImageWithCrane([string]$Image, [string]$CacheDir, $Credential) {
    if ($Image -notmatch '^registry\.elo\.com/[a-z0-9._/-]+:[A-Za-z0-9._-]+$') { throw "Imagen no válida para crane: $Image" }
    New-Item -ItemType Directory -Force -Path $CacheDir | Out-Null
    $tar = Get-CacheFileName $Image
    $script = 'crane auth login registry.elo.com -u "$REG_USER" -p "$REG_SECRET" >/dev/null && crane pull --platform linux/amd64 --format tarball "$IMG" "/out/$TAR.part" && mv "/out/$TAR.part" "/out/$TAR"'
    $env = @{ REG_USER = $Credential.user; REG_SECRET = $Credential.secret; IMG = $Image; TAR = $tar }
    Invoke-Docker @('run', '--rm', '-e', 'REG_USER', '-e', 'REG_SECRET', '-e', 'IMG', '-e', 'TAR', '-v', "${CacheDir}:/out", '--entrypoint', 'sh', 'gcr.io/go-containerregistry/crane:debug', '-c', $script) $env | Out-Null
    Join-Path $CacheDir $tar
}

function Wait-Until([scriptblock]$Condition, [int]$TimeoutSec, [string]$What) {
    $sw = [Diagnostics.Stopwatch]::StartNew()
    while ($sw.Elapsed.TotalSeconds -lt $TimeoutSec) {
        $r = & $Condition
        if ($r) { return $r }
        Start-Sleep -Seconds 5
    }
    throw "Tiempo agotado esperando: $What"
}

function Test-IxStatus([string]$Url) {
    try { (Invoke-WebRequest -UseBasicParsing -Uri $Url -TimeoutSec 10).StatusCode -eq 200 } catch { $false }
}

# Full installation: images, configuration, start, ELO setup, Indexserver answering.
function Install-EloDocker($Request) {
    $instance = Assert-InstanceName ([string]$Request.instance)
    Invoke-Docker @('info', '--format', '{{.ServerVersion}}') | Out-Null
    Get-EloStackInstaller | Out-Null
    $cfg = New-EloDockerConfig $Request
    Write-DockerProgress 3 "Configuración de la instancia '$instance' (ELO $($Request.version))"
    Write-DockerLog "Instancia '$instance' (ELO $($Request.version)), configuración en $($cfg.dir)"
    $preset = Resolve-EloPreset $Request
    if ($preset.license -eq 'pk' -and [string]$Request.licenseFile -notmatch '\.pk$') { Write-DockerLog 'ELO 25 espera la clave privada .pk' 'warn' }
    $cacheDir = if ($Request.imageCacheDir) { [string]$Request.imageCacheDir } else { (Get-CloneSettings).imageCacheDir }
    $saveToCache = $Request.saveToCache -ne $false
    Write-DockerLog "Caché de imágenes: $cacheDir"
    # Elasticsearch needs this in the Linux VM of Docker Desktop / WSL.
    Invoke-Docker @('run', '--rm', '--privileged', 'busybox:1.36', 'sysctl', '-w', 'vm.max_map_count=262144') -AllowFailure | Out-Null

    $compose = Get-ComposeArgs $instance
    $env = Get-ComposeEnvironment ([string]$Request.licenseFile)
    $images = @((Invoke-Docker ($compose + @('config', '--images')) $env).Out -split "`r?`n" | Where-Object { $_ } | Sort-Object -Unique)
    # The registry is only contacted for an image that is neither in Docker nor in the cache.
    $cred = $null
    $script:dockerUseCrane = [bool]$Request.useCrane
    $i = 0
    foreach ($image in $images) {
        $i++
        $short = ($image -split '/')[-1]
        Write-DockerProgress (5 + 60 * ($i - 1) / $images.Count) "Imagen $i de $($images.Count): $short"
        if ((Invoke-Docker @('image', 'inspect', $image) -AllowFailure).ExitCode -eq 0) { Write-DockerLog "[$i/$($images.Count)] ya está en Docker: $short"; continue }
        $cached = Join-Path $cacheDir (Get-CacheFileName $image)
        if (Test-Path -LiteralPath $cached) {
            Write-DockerLog "[$i/$($images.Count)] cargando desde la caché: $short"
            Invoke-Docker @('load', '-q', '-i', $cached) | Out-Null
            continue
        }
        if (-not $cred) {
            $cred = Read-RegistryCredentials ([string]$Request.credentialsFile)
            if (-not (Test-RegistrySecret $cred.user $cred.secret)) {
                Write-DockerLog 'El CLI secret guardado no es válido: se renueva con el login de ELO' 'warn'
                $cred = Update-RegistrySecret ([string]$Request.credentialsFile)
            }
            if (-not $script:dockerUseCrane) {
                $login = Invoke-Docker @('login', 'registry.elo.com', '-u', $cred.user, '--password-stdin') @{} $cred.secret -AllowFailure
                if ($login.ExitCode -eq 0) { Write-DockerLog 'Sesión iniciada en registry.elo.com' }
                else { Write-DockerLog "docker login rechazado por el daemon ($(($login.Err).Trim())); las imágenes de ELO se descargan con crane" 'warn'; $script:dockerUseCrane = $true }
            }
        }
        Write-DockerLog "[$i/$($images.Count)] descargando $image..."
        $sw = [Diagnostics.Stopwatch]::StartNew()
        $ok = $false
        for ($try = 1; $try -le 3 -and -not $ok; $try++) {
            try {
                if ($script:dockerUseCrane -and $image.StartsWith('registry.elo.com/')) {
                    if (-not (Test-RegistrySecret $cred.user $cred.secret)) {
                        Write-DockerLog '  el CLI secret ha dejado de valer: se renueva' 'warn'
                        $cred = Update-RegistrySecret ([string]$Request.credentialsFile)
                    }
                    $tar = Save-ImageWithCrane $image $cacheDir $cred
                    Invoke-Docker @('load', '-q', '-i', $tar) | Out-Null
                    Write-DockerLog "  crane: $([math]::Round((Get-Item -LiteralPath $tar).Length / 1GB, 2)) GB"
                    if (-not $saveToCache) { [IO.File]::Delete($tar) }
                } else {
                    Invoke-Docker @('pull', '-q', $image) | Out-Null
                    if ($saveToCache) { Invoke-Docker @('save', '-o', $cached, $image) | Out-Null }
                }
                $ok = $true
            } catch { Write-DockerLog "  intento $try fallido: $(($_.Exception.Message -split "`n")[-1])" 'warn'; Start-Sleep -Seconds (10 * $try) }
        }
        if (-not $ok) { throw "No se pudo descargar $image" }
        Write-DockerLog "  listo en $([int]$sw.Elapsed.TotalSeconds) s$(if ($saveToCache) { ' (guardada en la caché)' })"
    }

    Write-DockerProgress 66 'Arrancando los contenedores de ELO'
    Write-DockerLog 'Arrancando la pila...'
    Invoke-Docker ($compose + @('up', '-d')) $env | Out-Null
    Write-DockerProgress 70 'ix-setup está creando el repositorio (varios minutos)'
    Write-DockerLog 'Esperando a que ix-setup cree el repositorio (varios minutos)...'
    $state = Wait-Until {
        $s = (Invoke-Docker @('inspect', '-f', '{{.State.Status}}/{{.State.ExitCode}}', "$instance-ix-setup") -AllowFailure).Out.Trim()
        if ($s -match '^exited/') { $s } else { $null }
    } 1800 'ix-setup'
    if ($state -ne 'exited/0') {
        $logs = (Invoke-Docker @('logs', '--tail', '30', "$instance-ix-setup") -AllowFailure)
        throw "ix-setup terminó con $state`n$($logs.Out + $logs.Err)"
    }
    $status = "http://localhost:$($cfg.env.PORT_SERVER)/$($cfg.env.REPO)/ix?cmd=status"
    Write-DockerProgress 90 'Esperando al Indexserver'
    Wait-Until { Test-IxStatus $status } 900 'Indexserver' | Out-Null
    Write-DockerProgress 100 "ELO $($Request.version) en marcha"
    Write-DockerLog "ELO $($Request.version) en marcha: $status" 'success'
    Get-EloDockerInfo $instance
}

function Get-EloDockerInfo([string]$Instance) {
    $dir = Get-InstanceDir $Instance
    $env = Read-EnvFile (Join-Path $dir '.env')
    if (-not $env.Contains('REPO')) { throw "La instancia '$Instance' no está configurada" }
    $ps = Invoke-Docker @('ps', '-a', '--filter', "label=com.docker.compose.project=$Instance", '--format', '{{.Names}}|{{.State}}|{{.Status}}') -AllowFailure
    $base = "http://localhost:$($env.PORT_SERVER)/$($env.REPO)"
    [ordered]@{
        instance = $Instance; version = $env.ELO_VERSION_LINE; repository = $env.REPO
        containers = @(($ps.Out -split "`r?`n") | Where-Object { $_ } | ForEach-Object { $p = $_ -split '\|'; [ordered]@{ name = $p[0]; state = $p[1]; status = $p[2] } })
        links = [ordered]@{ webClient = "$base/plugin/de.elo.ix.plugin.proxy/web/"; adminConsole = "$base/plugin/de.elo.ix.plugin.proxy/ac/"; ix = "$base/ix"; status = "$base/ix?cmd=status" }
        # What the import tab needs to restore into this ELO (the passwords stay in the instance's .env).
        target = [ordered]@{ engine = 'postgresql'; host = '127.0.0.1'; port = [int]$env.PORT_POSTGRES; user = $env.DATABASE_USERNAME; container = "$Instance-server" }
    }
}

function Get-EloDockerSecret([string]$Instance, [string]$Name) { (Read-EnvFile (Join-Path (Get-InstanceDir $Instance) '.env'))[$Name] }

function Get-EloDockerInstances {
    $root = Join-Path $script:Root 'runtime\docker'
    if (-not (Test-Path -LiteralPath $root)) { return @() }
    @(Get-ChildItem -LiteralPath $root -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.env') } | ForEach-Object { try { Get-EloDockerInfo $_.Name } catch { } })
}

# start | stop | restart for the whole stack or for a list of services.
function Set-EloDockerState([string]$Instance, [string]$Action, [string[]]$Services = @(), [string]$LicenseFile = '') {
    if ($Action -notin 'start', 'stop', 'restart') { throw "Acción no válida: $Action" }
    $compose = Get-ComposeArgs (Assert-InstanceName $Instance)
    Invoke-Docker ($compose + @($Action) + @($Services | Where-Object { $_ })) (Get-ComposeEnvironment $LicenseFile) | Out-Null
}

# Removes an instance created by this app: containers, data volumes and network. Its images stay (a new
# installation reuses them) and so does its .env unless -Forget, so the passwords stay the same.
function Remove-EloDockerInstance([string]$Instance, [switch]$Forget) {
    $dir = Get-InstanceDir $Instance
    if (-not (Test-Path -LiteralPath (Join-Path $dir '.env'))) { throw "La instancia '$Instance' no la creó esta app" }
    Invoke-Docker ((Get-ComposeArgs $Instance) + @('--profile', 'as', '--profile', 'flows', 'down', '-v', '--remove-orphans')) (Get-ComposeEnvironment '') | Out-Null
    if ($Forget) { Remove-Item -LiteralPath $dir -Recurse -Force }
    Write-DockerLog "Instancia '$Instance' eliminada (contenedores y volúmenes; las imágenes se conservan)"
}

# Copies a folder of this machine into a container path and gives it the owner of that path.
function Copy-IntoContainer([string]$Container, [string]$From, [string]$To) {
    if ($To -notmatch '^/[A-Za-z0-9._/-]+$') { throw "Ruta de contenedor no válida: '$To'" }
    # The files belong to the user the ELO image runs as (1001 in the ECK images); when the image sets none, the
    # owner of the nearest existing folder is used. The missing part of the path is created.
    $image = (Invoke-Docker @('inspect', '-f', '{{.Config.Image}}', $Container)).Out.Trim()
    $user = (Invoke-Docker @('inspect', '-f', '{{.Config.User}}', $image) -AllowFailure).Out.Trim()
    $script = 'd="$T"; while [ ! -e "$d" ]; do d=$(dirname "$d"); done; stat -c %u:%g "$d"; mkdir -p "$T"'
    $found = (Invoke-Docker @('run', '--rm', '-u', '0', '-e', "T=$To", '--volumes-from', $Container, 'busybox:1.36', 'sh', '-c', $script)).Out.Trim()
    $owner = if ($user -match '^\d+(:\d+)?$') { if ($user -match ':') { $user } else { "${user}:0" } } else { $found }
    Invoke-Docker @('cp', "$From\.", "${Container}:$To") | Out-Null
    Invoke-Docker @('run', '--rm', '--volumes-from', $Container, '-u', '0', 'busybox:1.36', 'chown', '-R', $owner, $To) | Out-Null
    $owner
}

Export-ModuleMember -Function Get-EloDockerPresets, Install-EloDocker, Get-EloDockerInfo, Get-EloDockerInstances, Set-EloDockerState,
    New-EloDockerConfig, Get-EloStackInstaller, Copy-IntoContainer, Get-EloDockerSecret, Invoke-Docker, Remove-EloDockerInstance, Get-CloneSettings, Set-CloneSettings, Get-CachedVersions, Resolve-EloPreset
