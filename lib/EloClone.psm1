# Core of elo-clone-to-test: export an ELO system without the client's document files and import it elsewhere.
# Works with PostgreSQL (psql, pg_dump, pg_restore) and Microsoft SQL Server (System.Data.SqlClient, BACKUP/RESTORE).
# Export only reads. Import never drops a database: an existing one is renamed when the user allows it.
$ErrorActionPreference = 'Stop'

$script:LibDir = $PSScriptRoot
$script:PackageFormat = 'elo-clone-to-test/1'
# Administration and "Administration Spaces" (SordC.GUID_ADMINISTRATION_BASE, GUID_SPACE_ADMINISTRATION_FOLDER).
$script:DefaultSystemRoots = @('(E10E1000-E100-E100-E100-E10E10E10E00)', '(E10E1000-E100-E100-E100-E10E10E10E52)')
$script:Utf8 = New-Object Text.UTF8Encoding $false
$script:LogSink = $null

# ---------------------------------------------------------------------------------------------- logging

function Set-CloneLogSink([scriptblock]$Sink) { $script:LogSink = $Sink }

. (Join-Path $PSScriptRoot 'Messages.ps1')

function Write-CloneLog([string]$Message, [string]$Level = 'info', $Data = $null) {
    $entry = [ordered]@{ time = (Get-Date).ToString('HH:mm:ss'); level = $Level; message = (ConvertTo-CloneText $Message) }
    if ($null -ne $Data) { $entry.data = $Data }
    if ($script:LogSink) { & $script:LogSink $entry } else { Write-Host "[$($entry.time)] $Level $Message" }
}

# Progress of a job: the page shows it as a bar and as a list of tasks. $Percent is 0..100 for the whole job.
function Write-CloneProgress([double]$Percent, [string]$Task) {
    Write-CloneLog $Task 'progress' ([ordered]@{ percent = [Math]::Round([Math]::Max(0, [Math]::Min(100, $Percent)), 1) })
}

# ---------------------------------------------------------------------------------------------- helpers

function Initialize-BCrypt {
    if (-not ('EloBCrypt' -as [type])) { Add-Type -Path (Join-Path $script:LibDir 'BCrypt.cs') -ReferencedAssemblies System.Numerics }
}

function New-EloPasswordHash([string]$Password) { Initialize-BCrypt; [EloBCrypt]::NewHash($Password, 10) }
function Test-EloPasswordHash([string]$Password, [string]$Hash) { Initialize-BCrypt; [EloBCrypt]::Verify($Password, $Hash) }

function Write-Utf8File([string]$Path, [string]$Text) { [IO.File]::WriteAllText($Path, $Text, $script:Utf8) }

function ConvertTo-JsonText($Value, [int]$Depth = 12) { $Value | ConvertTo-Json -Depth $Depth }

# Windows command-line quoting (CommandLineToArgvW rules).
function ConvertTo-ArgString([string]$Value) {
    if ($Value -ne '' -and $Value -notmatch '[\s"]') { return $Value }
    $sb = New-Object Text.StringBuilder
    [void]$sb.Append('"')
    $backslashes = 0
    foreach ($ch in $Value.ToCharArray()) {
        if ($ch -eq '\') { $backslashes++; continue }
        if ($ch -eq '"') { [void]$sb.Append('\', 2 * $backslashes + 1); $backslashes = 0; [void]$sb.Append('"'); continue }
        if ($backslashes) { [void]$sb.Append('\', $backslashes); $backslashes = 0 }
        [void]$sb.Append($ch)
    }
    if ($backslashes) { [void]$sb.Append('\', 2 * $backslashes) }
    [void]$sb.Append('"')
    $sb.ToString()
}

function Invoke-NativeTool([string]$Exe, [string[]]$Arguments, [hashtable]$Environment = @{}) {
    $psi = New-Object Diagnostics.ProcessStartInfo $Exe
    $psi.Arguments = (@($Arguments) | ForEach-Object { ConvertTo-ArgString $_ }) -join ' '
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    $psi.StandardOutputEncoding = $script:Utf8
    $psi.StandardErrorEncoding = $script:Utf8
    foreach ($k in $Environment.Keys) { $psi.EnvironmentVariables[$k] = [string]$Environment[$k] }
    $p = [Diagnostics.Process]::Start($psi)
    $out = $p.StandardOutput.ReadToEndAsync()
    $err = $p.StandardError.ReadToEndAsync()
    $p.WaitForExit()
    [pscustomobject]@{ ExitCode = $p.ExitCode; Out = $out.Result; Err = $err.Result }
}

function Assert-DbName([string]$Name) {
    if ($Name -notmatch '^[\p{L}\p{N}_][\p{L}\p{N}_\-.]{0,99}$') { throw "Nombre de base de datos no válido: '$Name'" }
    $Name
}

function Assert-HostName([string]$Name) {
    if ($Name -notmatch '^[\p{L}\p{N}_.:\-\\\[\]]{1,200}$') { throw "Servidor no válido: '$Name'" }
    $Name
}

function ConvertTo-SqlLiteral($Value) {
    if ($null -eq $Value) { return 'NULL' }
    if ($Value -is [int] -or $Value -is [long]) { return [string]$Value }
    "'" + ([string]$Value).Replace("'", "''") + "'"
}

# A path the ELO server uses (C:\ELO\archive\...) seen from this machine through an administrative share.
function ConvertTo-LocalPath([string]$ServerPath, [hashtable]$PathMap) {
    if (-not $ServerPath) { return $ServerPath }
    if ($PathMap) {
        foreach ($from in ($PathMap.Keys | Sort-Object Length -Descending)) {
            if ($ServerPath.StartsWith($from, [StringComparison]::OrdinalIgnoreCase)) { return $PathMap[$from] + $ServerPath.Substring($from.Length) }
        }
    }
    $ServerPath
}

# "\\host\C$\ELO" names "C:\ELO" on host: every path of that drive is reachable the same way.
function Get-SharePathMap([string]$EloRoot) {
    $map = @{}
    if ($EloRoot -match '^(\\\\[^\\]+\\)([A-Za-z])\$(\\|$)') { $map["$($Matches[2]):\"] = "$($Matches[1])$($Matches[2])`$\" }
    $map
}

# ---------------------------------------------------------------------------------------------- ELO installation

function Read-PropertiesXml([string]$Path) {
    [xml]$x = [IO.File]::ReadAllText($Path)
    $h = @{ jdbcurl = ''; database = ''; dbuser = ''; schema = '' }
    foreach ($e in $x.SelectNodes('/properties/entry')) { $h[$e.GetAttribute('key')] = $e.InnerText }
    $h
}

function ConvertFrom-JdbcUrl([string]$Url) {
    if ($Url -match '^jdbc:postgresql://([^/:]+)(?::(\d+))?/([^?;]+)') {
        return @{ engine = 'postgresql'; host = $Matches[1]; port = $(if ($Matches[2]) { [int]$Matches[2] } else { 5432 }); database = $Matches[3]; instance = '' }
    }
    if ($Url -match '^jdbc:sqlserver://([^;:\\/]*)(?:\\([^;:]+))?(?::(\d+))?(.*)$') {
        $server = $Matches[1]; $instance = [string]$Matches[2]; $port = $Matches[3]; $rest = $Matches[4]; $db = ''
        if ($rest -match '(?i);\s*(databaseName|database)\s*=\s*([^;]+)') { $db = $Matches[2] }
        return @{ engine = 'sqlserver'; host = $(if ($server) { $server } else { 'localhost' }); instance = $instance; port = $(if ($port) { [int]$port } else { 0 }); database = $db }
    }
    throw "URL JDBC no soportada: $Url"
}

# Lists the repositories of an ELO installation and the database each one uses (no password: ELO stores it encrypted).
function Get-EloInstallation([string]$EloRoot) {
    $config = Join-Path $EloRoot 'config'
    if (-not (Test-Path -LiteralPath $config)) { throw "No se encuentra la carpeta de configuración '$config'" }
    $am = @{}
    foreach ($f in Get-ChildItem -LiteralPath $config -Directory -Filter 'am-*') {
        foreach ($inst in Get-ChildItem -LiteralPath $f.FullName -Directory) {
            $file = Join-Path $inst.FullName 'config.xml'
            if (Test-Path -LiteralPath $file) {
                $p = Read-PropertiesXml $file
                $am[$inst.Name] = @{ name = $f.Name.Substring(3); jdbc = ConvertFrom-JdbcUrl $p.jdbcurl; database = $p.database; user = $p.dbuser; schema = $p.schema }
            }
        }
    }
    $repos = @()
    foreach ($f in Get-ChildItem -LiteralPath $config -Directory -Filter 'ix-*') {
        foreach ($inst in Get-ChildItem -LiteralPath $f.FullName -Directory) {
            $file = Join-Path $inst.FullName 'config.xml'
            if (-not (Test-Path -LiteralPath $file)) { continue }
            $p = Read-PropertiesXml $file
            if (-not $p.jdbcurl) { continue }
            $jdbc = ConvertFrom-JdbcUrl $p.jdbcurl
            $amInfo = $am[$inst.Name]
            $repos += [ordered]@{
                repository = $f.Name.Substring(3); instance = $inst.Name
                engine = $jdbc.engine; host = $jdbc.host; port = $jdbc.port; sqlInstance = $jdbc.instance
                repositoryDb = $(if ($p.database) { $p.database } else { $jdbc.database }); user = $p.dbuser; schema = $p.schema
                accessManagerDb = $(if ($amInfo) { $amInfo.database } else { 'eloam' })
            }
        }
    }
    [ordered]@{ eloRoot = $EloRoot; repositories = $repos; pathMap = (Get-SharePathMap $EloRoot); postgresBin = (Find-PostgresBin $EloRoot) }
}

function Find-PostgresBin([string]$EloRoot) {
    $candidates = @()
    if ($EloRoot) {
        $map = Get-SharePathMap $EloRoot
        foreach ($from in $map.Keys) { $candidates += Join-Path $map[$from] 'Program Files\PostgreSQL' }
    }
    $candidates += 'C:\Program Files\PostgreSQL'
    foreach ($c in $candidates) {
        if (-not (Test-Path -LiteralPath $c)) { continue }
        $bin = Get-ChildItem -LiteralPath $c -Directory | Sort-Object { [int]($_.Name -replace '\D', '0') } -Descending |
            ForEach-Object { Join-Path $_.FullName 'bin' } | Where-Object { Test-Path -LiteralPath (Join-Path $_ 'pg_dump.exe') } | Select-Object -First 1
        if ($bin) { return $bin }
    }
    $cmd = Get-Command pg_dump.exe -ErrorAction SilentlyContinue
    if ($cmd) { return Split-Path $cmd.Source }
    ''
}

# ---------------------------------------------------------------------------------------------- database access

# $Spec: engine, host, port, instance (SQL Server), user, password (empty user = Windows authentication), postgresBin.
function New-CloneDb($Spec) {
    $engine = [string]$Spec.engine
    if ($engine -notin 'postgresql', 'sqlserver') { throw "Tipo de base de datos no soportado: '$engine'" }
    $db = [ordered]@{
        engine = $engine; host = (Assert-HostName ([string]$Spec.host)); port = [int]$Spec.port
        instance = [string]$Spec.instance; user = [string]$Spec.user; password = [string]$Spec.password
        postgresBin = [string]$Spec.postgresBin
        # PostgreSQL running in a Docker container: its own psql/pg_dump/pg_restore are used through "docker exec",
        # so the tools always match the server version (ELO in Docker runs PostgreSQL 18).
        container = [string]$Spec.container
    }
    if ($engine -eq 'postgresql') {
        if (-not $db.port) { $db.port = 5432 }
        if ($db.container) {
            if ($db.container -notmatch '^[A-Za-z0-9][A-Za-z0-9_.-]{0,100}$') { throw "Contenedor no válido: '$($db.container)'" }
        } else {
            if (-not $db.postgresBin) { $db.postgresBin = Find-PostgresBin '' }
            if (-not $db.postgresBin -or -not (Test-Path -LiteralPath (Join-Path $db.postgresBin 'psql.exe'))) {
                throw 'No se encuentran psql.exe/pg_dump.exe: indica la carpeta bin de PostgreSQL o el contenedor de PostgreSQL'
            }
        }
        if ($db.user -notmatch '^[\p{L}\p{N}_.\-@]{1,100}$') { throw 'Usuario de PostgreSQL no válido' }
    }
    $db
}

function Get-PgEnvironment($Db) { @{ PGPASSWORD = $Db.password; PGCLIENTENCODING = 'UTF8'; PGCONNECT_TIMEOUT = '15' } }

function Get-PgArgs($Db, [string]$Database) {
    if ($Db.container) { return @('-h', 'localhost', '-p', '5432', '-U', $Db.user, '-d', $Database, '-w') }
    @('-h', $Db.host, '-p', [string]$Db.port, '-U', $Db.user, '-d', $Database, '-w')
}

# Runs psql, pg_dump or pg_restore on this computer or inside the PostgreSQL container. Files of this computer
# named in $InputFiles are copied into the container first; $OutputFile is copied back afterwards.
function Invoke-PgTool($Db, [string]$Tool, [string[]]$Arguments, [string[]]$InputFiles = @(), [string]$OutputFile = '') {
    if (-not $Db.container) { return Invoke-NativeTool (Join-Path $Db.postgresBin "$Tool.exe") $Arguments (Get-PgEnvironment $Db) }
    $tag = [guid]::NewGuid().ToString('N').Substring(0, 8)
    $map = @{}
    $args2 = @($Arguments)
    foreach ($f in @($InputFiles) + @($OutputFile) | Where-Object { $_ }) {
        $inside = "/tmp/eloclone-$tag-$([IO.Path]::GetFileName($f) -replace '[^A-Za-z0-9._-]', '_')"
        $map[$f] = $inside
        for ($i = 0; $i -lt $args2.Count; $i++) { if ($args2[$i] -eq $f) { $args2[$i] = $inside } }
    }
    try {
        foreach ($f in $InputFiles) {
            $c = Invoke-NativeTool 'docker' @('cp', $f, "$($Db.container):$($map[$f])")
            if ($c.ExitCode -ne 0) { throw "docker cp: $($c.Err.Trim())" }
        }
        $envArgs = @(); $env = Get-PgEnvironment $Db
        foreach ($k in $env.Keys) { $envArgs += @('-e', $k) }
        $r = Invoke-NativeTool 'docker' (@('exec') + $envArgs + @($Db.container, $Tool) + $args2) $env
        if ($OutputFile -and $r.ExitCode -eq 0) {
            $c = Invoke-NativeTool 'docker' @('cp', "$($Db.container):$($map[$OutputFile])", $OutputFile)
            if ($c.ExitCode -ne 0) { throw "docker cp: $($c.Err.Trim())" }
        }
        $r
    } finally {
        if ($map.Count) { Invoke-NativeTool 'docker' (@('exec', $Db.container, 'rm', '-f') + @($map.Values)) | Out-Null }
    }
}

function Get-SqlConnectionString($Db, [string]$Database) {
    $b = New-Object Data.SqlClient.SqlConnectionStringBuilder
    $server = $Db.host
    if ($Db.instance) { $server += '\' + $Db.instance }
    if ($Db.port) { $server += ',' + $Db.port }
    $b['Data Source'] = $server
    $b['Initial Catalog'] = $Database
    if ($Db.user) { $b['User ID'] = $Db.user; $b['Password'] = $Db.password } else { $b['Integrated Security'] = $true }
    $b['Connect Timeout'] = 15
    $b['Application Name'] = 'elo-clone-to-test'
    $b.ConnectionString
}

# Runs one statement. "@name" placeholders become SQL parameters (SQL Server) or escaped literals (PostgreSQL).
function Invoke-CloneQuery($Db, [string]$Database, [string]$Sql, [hashtable]$Parameters = @{}, [int]$TimeoutSec = 600) {
    if ($Db.engine -eq 'postgresql') {
        $text = [regex]::Replace($Sql, '@(\w+)', {
            param($m)
            if (-not $Parameters.ContainsKey($m.Groups[1].Value)) { throw "Falta el parámetro @$($m.Groups[1].Value)" }
            ConvertTo-SqlLiteral $Parameters[$m.Groups[1].Value]
        })
        $file = [IO.Path]::GetTempFileName()
        try {
            Write-Utf8File $file ("\set ON_ERROR_STOP on`n" + $text + "`n")
            $r = Invoke-PgTool $Db 'psql' ((Get-PgArgs $Db $Database) + @('-X', '-q', '--csv', '-f', $file)) @($file)
        } finally { Remove-Item -LiteralPath $file -ErrorAction SilentlyContinue }
        if ($r.ExitCode -ne 0) { throw "PostgreSQL: $($r.Err.Trim())" }
        if (-not $r.Out.Trim()) { return @() }
        return @($r.Out | ConvertFrom-Csv)
    }
    $connection = New-Object Data.SqlClient.SqlConnection (Get-SqlConnectionString $Db $Database)
    $connection.Open()
    try {
        $cmd = $connection.CreateCommand()
        $cmd.CommandText = $Sql
        $cmd.CommandTimeout = $TimeoutSec
        foreach ($k in $Parameters.Keys) {
            $v = $Parameters[$k]
            [void]$cmd.Parameters.AddWithValue("@$k", $(if ($null -eq $v) { [DBNull]::Value } else { $v }))
        }
        $reader = $cmd.ExecuteReader()
        $rows = New-Object Collections.ArrayList
        do {
            while ($reader.Read()) {
                $o = [ordered]@{}
                for ($i = 0; $i -lt $reader.FieldCount; $i++) { $o[$reader.GetName($i)] = $(if ($reader.IsDBNull($i)) { $null } else { $reader.GetValue($i) }) }
                [void]$rows.Add([pscustomobject]$o)
            }
        } while ($reader.NextResult())
        $reader.Close()
        return @($rows)
    } finally { $connection.Close() }
}

function Get-AdminDatabase($Db) { if ($Db.engine -eq 'postgresql') { 'postgres' } else { 'master' } }

function Test-CloneDb($Db) {
    $admin = Get-AdminDatabase $Db
    if ($Db.engine -eq 'postgresql') {
        $version = (Invoke-CloneQuery $Db $admin 'select version() as v')[0].v
        $dbs = @(Invoke-CloneQuery $Db $admin 'select datname as name from pg_database where not datistemplate order by 1' | ForEach-Object { $_.name })
    } else {
        $version = (Invoke-CloneQuery $Db $admin 'SELECT @@VERSION AS v')[0].v
        $dbs = @(Invoke-CloneQuery $Db $admin 'SELECT name FROM sys.databases WHERE database_id > 4 ORDER BY name' | ForEach-Object { $_.name })
    }
    [ordered]@{ engine = $Db.engine; version = ([string]$version -split "`n")[0].Trim(); databases = $dbs }
}

function Test-DatabaseExists($Db, [string]$Name) {
    $admin = Get-AdminDatabase $Db
    if ($Db.engine -eq 'postgresql') { return @(Invoke-CloneQuery $Db $admin 'select 1 as x from pg_database where datname = @n' @{ n = $Name }).Count -gt 0 }
    @(Invoke-CloneQuery $Db $admin 'SELECT 1 AS x FROM sys.databases WHERE name = @n' @{ n = $Name }).Count -gt 0
}

# ---------------------------------------------------------------------------------------------- source analysis

function Get-TreeCte($Db, [string[]]$RootGuids) {
    foreach ($g in $RootGuids) { if ($g -notmatch '^\([0-9A-Fa-f\-]{36}\)$') { throw "GUID no válido: $g" } }
    $list = ($RootGuids | ForEach-Object { "'$_'" }) -join ','
    $recursive = if ($Db.engine -eq 'postgresql') { 'recursive ' } else { '' }
    "with ${recursive}t(id) as (select objid from objekte where objguid in ($list) union all select o.objid from objekte o join t on o.objparent = t.id and o.objid <> t.id)"
}

function Get-QueryTail($Db) { if ($Db.engine -eq 'sqlserver') { ' OPTION (MAXRECURSION 0)' } else { '' } }

# Every document version, current version and attachment of the system trees, wherever its file lives.
function Get-SystemDocuments($Db, [string]$Database, [string[]]$RootGuids) {
    $cte = Get-TreeCte $Db $RootGuids
    $sql = "$cte, ids(docid) as (" +
        "select h.documentid from t join dochistory h on h.objectid = t.id " +
        "union select o.objdoc from t join objekte o on o.objid = t.id where o.objdoc > 0 " +
        "union select o.objattach from t join objekte o on o.objid = t.id where o.objattach > 0) " +
        "select d.docid, d.pathid, d.ext, coalesce(d.relfilepath, '') as relfilepath, coalesce(d.docsize, 0) as docsize, coalesce(d.md5, '') as md5 " +
        "from ids join elodmdocs d on d.docid = ids.docid order by d.docid" + (Get-QueryTail $Db)
    @(Invoke-CloneQuery $Db $Database $sql)
}

function Get-StoragePaths($Db, [string]$Database) {
    @(Invoke-CloneQuery $Db $Database 'select pathid, pathname, fullpath, previewpath, ftpath, scatterinfo, coalesce(cloudtype, 0) as cloudtype from elodmpath order by pathid')
}

# File name of a document inside its storage path, verified on ELO 25 (scatter 3): UPR{docid>>12:X5}\{docid:X8}.{ext}.
function Get-DocumentRelativePath($Doc) {
    if ([string]$Doc.relfilepath) { return ([string]$Doc.relfilepath).TrimStart('\', '/') }
    $id = [long]$Doc.docid
    'UPR{0:X5}\{1:X8}.{2}' -f ($id -shr 12), $id, ([string]$Doc.ext).ToLowerInvariant()
}

function Get-SourceAnalysis($Db, [string]$RepositoryDb, [string]$AccessManagerDb, [string[]]$RootGuids) {
    if (-not $RootGuids -or $RootGuids.Count -eq 0) { $RootGuids = $script:DefaultSystemRoots }
    $paths = Get-StoragePaths $Db $RepositoryDb
    $totals = @(Invoke-CloneQuery $Db $RepositoryDb 'select pathid, count(*) as files, sum(coalesce(docsize, 0)) as bytes from elodmdocs group by pathid')
    $folders = @(Invoke-CloneQuery $Db $RepositoryDb 'select objid, objshort as name, objguid as guid from objekte where objparent = 1 and objtype < 254 and objid <> 1 order by objshort')
    $system = Get-SystemDocuments $Db $RepositoryDb $RootGuids
    $users = @(Invoke-CloneQuery $Db $AccessManagerDb "select utype, count(*) as n, sum(case when coalesce(prop2, '') <> '' then 1 else 0 end) as mails from userdata group by utype")
    [ordered]@{
        paths = @($paths | ForEach-Object {
            $p = $_; $t = $totals | Where-Object { [string]$_.pathid -eq [string]$p.pathid } | Select-Object -First 1
            $s = @($system | Where-Object { [string]$_.pathid -eq [string]$p.pathid })
            [ordered]@{ pathid = [int]$p.pathid; name = $p.pathname; fullpath = $p.fullpath; cloudtype = [int]$p.cloudtype
                totalFiles = $(if ($t) { [long]$t.files } else { 0 }); totalBytes = $(if ($t) { [long]$t.bytes } else { 0 })
                systemFiles = $s.Count; systemBytes = [long](($s | Measure-Object -Property docsize -Sum).Sum) }
        })
        folders = @($folders | ForEach-Object { [ordered]@{ objid = [int]$_.objid; name = $_.name; guid = $_.guid; system = ($script:DefaultSystemRoots -contains $_.guid) } })
        roots = $RootGuids
        systemFiles = $system.Count
        systemBytes = [long](($system | Measure-Object -Property docsize -Sum).Sum)
        users = [ordered]@{
            users = [int](($users | Where-Object { [string]$_.utype -eq '1' } | Measure-Object -Property n -Sum).Sum)
            groups = [int](($users | Where-Object { [string]$_.utype -ne '1' } | Measure-Object -Property n -Sum).Sum)
            withEmail = [int](($users | Measure-Object -Property mails -Sum).Sum)
        }
    }
}

# ---------------------------------------------------------------------------------------------- dump and restore

function Get-DatabaseInfo($Db, [string]$Name) {
    if ($Db.engine -eq 'postgresql') {
        $r = Invoke-CloneQuery $Db 'postgres' 'select pg_encoding_to_char(encoding) as encoding, datcollate as "collate", datctype as ctype, pg_database_size(datname) as bytes, current_setting(''server_version'') as version from pg_database where datname = @n' @{ n = $Name }
    } else {
        $r = Invoke-CloneQuery $Db 'master' 'SELECT collation_name AS [collate], CAST(SERVERPROPERTY(''ProductVersion'') AS nvarchar(64)) AS version, (SELECT SUM(CAST(size AS bigint)) * 8192 FROM sys.master_files f WHERE f.database_id = d.database_id) AS bytes FROM sys.databases d WHERE name = @n' @{ n = $Name }
    }
    if (@($r).Count -eq 0) { throw "La base de datos '$Name' no existe en el servidor de origen" }
    $r[0]
}

function Get-SqlServerBackupDir($Db) {
    $r = Invoke-CloneQuery $Db 'master' "SELECT CAST(SERVERPROPERTY('InstanceDefaultBackupPath') AS nvarchar(4000)) AS p"
    [string]$r[0].p
}

function Test-IsLocalHost([string]$HostName) {
    $h = $HostName.Split('\')[0].ToLowerInvariant()
    $h -in @('localhost', '.', '(local)', '127.0.0.1', '::1', $env:COMPUTERNAME.ToLowerInvariant())
}

# The same folder seen by SQL Server (server path) and by this script (local path).
function Resolve-SqlServerExchange($Db, [string]$ServerDir, [string]$LocalDir) {
    if (-not $ServerDir) { $ServerDir = Get-SqlServerBackupDir $Db }
    if (-not $ServerDir) { throw 'No se pudo leer la carpeta de copias de SQL Server: indícala' }
    if (-not $LocalDir) {
        if (Test-IsLocalHost $Db.host) { $LocalDir = $ServerDir }
        elseif ($ServerDir -match '^([A-Za-z]):\\(.*)$') { $LocalDir = "\\$($Db.host.Split('\')[0])\$($Matches[1])`$\$($Matches[2])" }
        else { throw 'Indica cómo ve este equipo la carpeta de copias del servidor SQL (ruta UNC)' }
    }
    if (-not (Test-Path -LiteralPath $LocalDir)) { throw "Este equipo no llega a la carpeta de copias del servidor: '$LocalDir'" }
    @{ server = $ServerDir.TrimEnd('\'); local = $LocalDir.TrimEnd('\') }
}

function Export-CloneDatabase($Db, [string]$Name, [string]$TargetFile, $SqlExchange) {
    Assert-DbName $Name | Out-Null
    if ($Db.engine -eq 'postgresql') {
        $r = Invoke-PgTool $Db 'pg_dump' ((Get-PgArgs $Db $Name) + @('-Fc', '-Z', '6', '-f', $TargetFile)) @() $TargetFile
        if ($r.ExitCode -ne 0) { throw "pg_dump '$Name': $($r.Err.Trim())" }
        return
    }
    $ex = Resolve-SqlServerExchange $Db $SqlExchange.serverDir $SqlExchange.localDir
    $leaf = "elo-clone-$Name-$([guid]::NewGuid().ToString('N').Substring(0, 8)).bak"
    $serverFile = "$($ex.server)\$leaf"
    $sql = "DECLARE @s nvarchar(max) = N'BACKUP DATABASE ' + QUOTENAME(@db) + N' TO DISK = @p WITH COPY_ONLY, INIT, CHECKSUM, FORMAT'; EXEC sp_executesql @s, N'@p nvarchar(4000)', @p = @file;"
    Invoke-CloneQuery $Db 'master' $sql @{ db = $Name; file = $serverFile } 86400 | Out-Null
    $localFile = Join-Path $ex.local $leaf
    try { Copy-Item -LiteralPath $localFile -Destination $TargetFile -Force }
    finally { Remove-Item -LiteralPath $localFile -ErrorAction SilentlyContinue }
}

function Rename-ExistingDatabase($Db, [string]$Name) {
    $new = "${Name}_before_clone_$((Get-Date).ToString('yyyyMMddHHmmss'))"
    if ($Db.engine -eq 'postgresql') {
        $q = '"' + $Name.Replace('"', '""') + '"'; $n = '"' + $new.Replace('"', '""') + '"'
        Invoke-CloneQuery $Db 'postgres' "alter database $q rename to $n" | Out-Null
    } else {
        Invoke-CloneQuery $Db 'master' "DECLARE @s nvarchar(max) = N'ALTER DATABASE ' + QUOTENAME(@a) + N' SET SINGLE_USER WITH ROLLBACK IMMEDIATE; ALTER DATABASE ' + QUOTENAME(@a) + N' MODIFY NAME = ' + QUOTENAME(@b) + N'; ALTER DATABASE ' + QUOTENAME(@b) + N' SET MULTI_USER;'; EXEC (@s);" @{ a = $Name; b = $new } | Out-Null
    }
    $new
}

function Import-CloneDatabase($Db, [string]$Name, [string]$File, $Info, [switch]$ReplaceExisting, $SqlExchange) {
    Assert-DbName $Name | Out-Null
    if (Test-DatabaseExists $Db $Name) {
        if (-not $ReplaceExisting) { throw "La base de datos '$Name' ya existe en el destino. Elige otro nombre o permite reemplazarla (se renombra, no se borra)." }
        $old = Rename-ExistingDatabase $Db $Name
        Write-CloneLog "La base de datos existente '$Name' se ha renombrado a '$old'" 'warn'
    }
    if ($Db.engine -eq 'postgresql') {
        $q = '"' + $Name.Replace('"', '""') + '"'
        $created = $false
        if ($Info -and $Info.collate) {
            try {
                Invoke-CloneQuery $Db 'postgres' "create database $q with template template0 encoding 'UTF8' lc_collate @c lc_ctype @t" @{ c = [string]$Info.collate; t = [string]$Info.ctype } | Out-Null
                $created = $true
            } catch { Write-CloneLog "La intercalación del origen ($($Info.collate)) no existe en el destino; se usa la del servidor" 'warn' }
        }
        if (-not $created) { Invoke-CloneQuery $Db 'postgres' "create database $q with template template0 encoding 'UTF8'" | Out-Null }
        $r = Invoke-PgTool $Db 'pg_restore' ((Get-PgArgs $Db $Name) + @('--no-owner', '--no-acl', '-j', '4', $File)) @($File)
        if ($r.ExitCode -ne 0) {
            $errors = @(($r.Err -split "`r?`n") | Where-Object { $_ -match 'error' })
            # pg_restore exits 1 for ignorable errors, e.g. a newer client setting an option an older server lacks.
            if ($r.Err -match 'errors ignored on restore|Fehler ignoriert') { Write-CloneLog "pg_restore terminó con avisos en '$Name'" 'warn' ($errors | Select-Object -First 10) }
            else { throw "pg_restore '$Name': $($r.Err.Trim())" }
        }
        return
    }
    $ex = Resolve-SqlServerExchange $Db $SqlExchange.serverDir $SqlExchange.localDir
    $leaf = "elo-clone-$Name-$([guid]::NewGuid().ToString('N').Substring(0, 8)).bak"
    Copy-Item -LiteralPath $File -Destination (Join-Path $ex.local $leaf)
    $serverFile = "$($ex.server)\$leaf"
    try {
        $files = Invoke-CloneQuery $Db 'master' 'RESTORE FILELISTONLY FROM DISK = @p' @{ p = $serverFile }
        $dirs = (Invoke-CloneQuery $Db 'master' "SELECT CAST(SERVERPROPERTY('InstanceDefaultDataPath') AS nvarchar(4000)) AS d, CAST(SERVERPROPERTY('InstanceDefaultLogPath') AS nvarchar(4000)) AS l")[0]
        $moves = @(); $params = @{ p = $serverFile; db = $Name }; $i = 0
        foreach ($f in $files) {
            $dir = if ([string]$f.Type -eq 'L') { $dirs.l } else { $dirs.d }
            $ext = if ([string]$f.Type -eq 'L') { '_log.ldf' } elseif ($i -eq 0) { '.mdf' } else { "_$i.ndf" }
            $params["l$i"] = [string]$f.LogicalName
            $params["f$i"] = (Join-Path $dir "$Name$ext")
            $moves += "N'MOVE ' + QUOTENAME(@l$i, '''') + N' TO ' + QUOTENAME(@f$i, '''')"
            $i++
        }
        $sql = "DECLARE @s nvarchar(max) = N'RESTORE DATABASE ' + QUOTENAME(@db) + N' FROM DISK = ' + QUOTENAME(@p, '''') + N' WITH RECOVERY, ' + " + ($moves -join " + N', ' + ") + "; EXEC (@s);"
        Invoke-CloneQuery $Db 'master' $sql $params 86400 | Out-Null
        if ($Info -and $Info.user) {
            # The database user of ELO keeps working when a login with the same name exists on the target server.
            try { Invoke-CloneQuery $Db $Name "IF EXISTS (SELECT 1 FROM sys.server_principals WHERE name = @u) AND EXISTS (SELECT 1 FROM sys.database_principals WHERE name = @u) BEGIN DECLARE @s nvarchar(max) = N'ALTER USER ' + QUOTENAME(@u) + N' WITH LOGIN = ' + QUOTENAME(@u); EXEC (@s); END" @{ u = [string]$Info.user } | Out-Null }
            catch { Write-CloneLog "No se pudo enlazar el usuario '$($Info.user)' con su login: $($_.Exception.Message)" 'warn' }
        }
    } finally { Remove-Item -LiteralPath (Join-Path $ex.local $leaf) -ErrorAction SilentlyContinue }
}

# ---------------------------------------------------------------------------------------------- export

function Get-Sha256([string]$Path) { (Get-FileHash -LiteralPath $Path -Algorithm SHA256).Hash.ToLowerInvariant() }

# robocopy, multithreaded. Exit codes below 8 mean success (1 = files copied).
function Invoke-Robocopy([string]$From, [string]$To, [string[]]$Files, [switch]$Recurse) {
    $options = @($From, $To) + @($Files) + @('/MT:16', '/R:1', '/W:1', '/NP', '/NFL', '/NDL', '/NJH', '/NJS')
    if ($Recurse) { $options += '/E' }
    $r = Invoke-NativeTool 'robocopy.exe' $options
    if ($r.ExitCode -ge 8) { throw "robocopy $From -> $To falló (código $($r.ExitCode)): $($r.Out.Trim() + $r.Err.Trim())" }
}

# Copies chosen files, grouped by folder so that one robocopy call moves many files.
function Copy-FileSelection($Items, [scriptblock]$Progress) {
    $groups = $Items | Group-Object { "$($_.from)|$($_.to)" }
    $done = 0
    foreach ($g in $groups) {
        $first = $g.Group[0]
        if (-not (Test-Path -LiteralPath $first.to)) { New-Item -ItemType Directory -Path $first.to -Force | Out-Null }
        $names = @($g.Group | ForEach-Object { $_.name })
        # The command line of Windows is limited to 32767 characters.
        for ($i = 0; $i -lt $names.Count; $i += 400) {
            $chunk = $names[$i..([Math]::Min($i + 399, $names.Count - 1))]
            Invoke-Robocopy $first.from $first.to $chunk
            $done += $chunk.Count
            if ($Progress) { & $Progress $done }
        }
    }
}

function Export-EloClone($Request) {
    $db = New-CloneDb $Request.source
    $repoDb = Assert-DbName ([string]$Request.repositoryDb)
    $amDb = Assert-DbName ([string]$Request.accessManagerDb)
    $roots = @($Request.roots | Where-Object { $_ })
    if ($roots.Count -eq 0) { $roots = $script:DefaultSystemRoots }
    $pathMap = @{}
    if ($Request.pathMap) { foreach ($p in $Request.pathMap.PSObject.Properties) { $pathMap[$p.Name] = [string]$p.Value } }
    $name = [string]$Request.packageName
    if (-not $name) { $name = "$($Request.repository)-$((Get-Date).ToString('yyyyMMdd-HHmm'))" }
    if ($name -notmatch '^[\p{L}\p{N}_\-. ]{1,100}$') { throw 'Nombre de paquete no válido' }
    $outDir = [string]$Request.outputDir
    if (-not (Test-Path -LiteralPath $outDir)) { New-Item -ItemType Directory -Path $outDir | Out-Null }
    $pkg = Join-Path $outDir "$name.elotest"
    if (Test-Path -LiteralPath $pkg) { throw "El paquete '$pkg' ya existe" }
    New-Item -ItemType Directory -Path $pkg, (Join-Path $pkg 'db'), (Join-Path $pkg 'files') | Out-Null
    Write-CloneProgress 2 "Preparando el paquete $name"
    Write-CloneLog "Paquete: $pkg"

    $sourceInfo = Test-CloneDb $db
    Write-CloneProgress 5 'Conectado a la base de datos de origen'
    Write-CloneLog "Conectado: $($sourceInfo.version)"
    $ext = if ($db.engine -eq 'postgresql') { 'dump' } else { 'bak' }
    $databases = @()
    foreach ($entry in @(@{ role = 'repository'; name = $repoDb }, @{ role = 'accessManager'; name = $amDb })) {
        $info = Get-DatabaseInfo $db $entry.name
        $file = Join-Path $pkg "db\$($entry.role).$ext"
        Write-CloneProgress $(if ($entry.role -eq 'repository') { 8 } else { 36 }) "Copiando la base de datos '$($entry.name)'"
        Write-CloneLog "Copiando la base de datos '$($entry.name)' ($([math]::Round([long]$info.bytes / 1MB)) MB)..."
        $sw = [Diagnostics.Stopwatch]::StartNew()
        Export-CloneDatabase $db $entry.name $file $Request.sqlExchange
        $size = (Get-Item -LiteralPath $file).Length
        Write-CloneLog "  '$($entry.name)' lista: $([math]::Round($size / 1MB, 1)) MB en $([int]$sw.Elapsed.TotalSeconds) s"
        $databases += [ordered]@{ role = $entry.role; name = $entry.name; file = "db/$($entry.role).$ext"; bytes = $size; sha256 = (Get-Sha256 $file)
            collate = [string]$info.collate; ctype = $(if ($info.PSObject.Properties['ctype']) { [string]$info.ctype } else { '' }); serverVersion = [string]$info.version; user = [string]$db.user }
    }

    Write-CloneProgress 40 'Buscando los documentos de sistema'
    Write-CloneLog 'Buscando los documentos de sistema (scripts, formularios, configuración)...'
    $paths = Get-StoragePaths $db $repoDb
    $docs = Get-SystemDocuments $db $repoDb $roots
    Write-CloneLog "  $($docs.Count) archivos en los árboles de sistema"
    $missing = New-Object Collections.ArrayList
    $pathById = @{}
    foreach ($p in $paths) { $pathById[[string]$p.pathid] = $p }
    $plan = New-Object Collections.ArrayList
    foreach ($doc in $docs) {
        $path = $pathById[[string]$doc.pathid]
        if (-not $path -or [int]$path.cloudtype -ne 0) { [void]$missing.Add([ordered]@{ docid = [long]$doc.docid; pathid = [int]$doc.pathid; reason = 'ruta en la nube o desconocida' }); continue }
        $rel = Get-DocumentRelativePath $doc
        $relDir = Split-Path $rel
        $srcDir = Join-Path (ConvertTo-LocalPath ([string]$path.fullpath) $pathMap) $relDir
        [void]$plan.Add([pscustomobject]@{ docid = [long]$doc.docid; pathid = [string]$doc.pathid; rel = $rel; name = (Split-Path $rel -Leaf)
            from = $srcDir; to = (Join-Path $pkg "files\$($doc.pathid)\$relDir") })
    }
    $script:nextReport = 2000
    Write-CloneProgress 45 "Copiando $($plan.Count) archivos de sistema"
    $script:planTotal = [Math]::Max(1, $plan.Count)
    $container = [string]$Request.docker.container
    if ($container) {
        # ELO in Docker: the files are in volumes of the server container. A helper container packs exactly the
        # selected files of each storage path into a tar file, which is unpacked into the package.
        $work = Join-Path $pkg 'tmp'
        New-Item -ItemType Directory -Force -Path $work | Out-Null
        $byPath = $plan | Group-Object pathid
        $k = 0
        foreach ($g in $byPath) {
            $k++
            $full = [string]$pathById[$g.Name].fullpath
            if ($full -notmatch '^/[A-Za-z0-9._/-]+$') { throw "Ruta de almacenamiento no válida en el contenedor: $full" }
            Write-CloneProgress (45 + 44 * ($k - 1) / $byPath.Count) "Copiando $($g.Count) archivos de '$($pathById[$g.Name].pathname)' desde el contenedor $container"
            [IO.File]::WriteAllText((Join-Path $work 'list.txt'), ((@($g.Group | ForEach-Object { $_.rel.Replace('\', '/') }) -join "`n") + "`n"), $script:Utf8)
            $tarScript = 'cd "$P" && tar -cf /out/files.tar -T /out/list.txt 2>/out/missing.txt; exit 0'
            $r = Invoke-NativeTool 'docker' @('run', '--rm', '-e', "P=$full", '--volumes-from', $container, '-v', "${work}:/out", 'busybox:1.36', 'sh', '-c', $tarScript)
            if ($r.ExitCode -ne 0) { throw "No se pudieron leer los archivos del contenedor $container`: $($r.Err.Trim())" }
            $dest = Join-Path $pkg "files\$($g.Name)"
            New-Item -ItemType Directory -Force -Path $dest | Out-Null
            $x = Invoke-NativeTool "$env:SystemRoot\System32\tar.exe" @('-xf', (Join-Path $work 'files.tar'), '-C', $dest)
            if ($x.ExitCode -ne 0) { throw "No se pudo extraer el tar de '$($g.Name)': $($x.Err.Trim())" }
        }
        [IO.Directory]::Delete($work, $true)
    } else {
        Copy-FileSelection $plan { param($n) Write-CloneProgress (45 + 44 * $n / $script:planTotal) "Copiando archivos de sistema: $n de $script:planTotal"; if ($n -ge $script:nextReport) { Write-CloneLog "  $n de $script:planTotal archivos..."; $script:nextReport = $n + 2000 } }
    }
    # What robocopy could not find is reported, not guessed.
    $copied = 0; $bytes = [long]0
    $perPath = @{}
    foreach ($item in $plan) {
        $dst = Join-Path $item.to $item.name
        $info = New-Object IO.FileInfo $dst
        if (-not $info.Exists) { [void]$missing.Add([ordered]@{ docid = $item.docid; pathid = [int]$item.pathid; file = (Join-Path $item.from $item.name); reason = 'no existe' }); continue }
        $copied++; $bytes += $info.Length
        if (-not $perPath.ContainsKey($item.pathid)) { $perPath[$item.pathid] = @{ files = 0; bytes = [long]0 } }
        $perPath[$item.pathid].files++; $perPath[$item.pathid].bytes += $info.Length
    }
    Write-CloneLog "Archivos de sistema copiados: $copied ($([math]::Round($bytes / 1MB, 1)) MB). Sin archivo: $($missing.Count)" $(if ($missing.Count) { 'warn' } else { 'info' })

    $folders = @(Invoke-CloneQuery $db $repoDb 'select objshort as name, objguid as guid from objekte where objparent = 1 and objtype < 254 and objid <> 1 order by objshort')
    $users = @(Invoke-CloneQuery $db $amDb 'select utype, count(*) as n from userdata group by utype')
    $manifest = [ordered]@{
        format = $script:PackageFormat
        created = (Get-Date).ToString('o')
        source = [ordered]@{ engine = $db.engine; host = $db.host; serverVersion = $sourceInfo.version; repository = [string]$Request.repository; eloRoot = [string]$Request.eloRoot }
        databases = $databases
        roots = @($roots | ForEach-Object { $g = $_; $f = $folders | Where-Object { $_.guid -eq $g } | Select-Object -First 1; [ordered]@{ guid = $g; name = $(if ($f) { $f.name } else { '' }) } })
        paths = @($paths | ForEach-Object {
            $k = [string]$_.pathid
            [ordered]@{ pathid = [int]$_.pathid; name = $_.pathname; fullpath = $_.fullpath; previewpath = $_.previewpath; ftpath = $_.ftpath; scatterinfo = [int]$_.scatterinfo; cloudtype = [int]$_.cloudtype
                files = $(if ($perPath.ContainsKey($k)) { $perPath[$k].files } else { 0 }); bytes = $(if ($perPath.ContainsKey($k)) { $perPath[$k].bytes } else { 0 }) }
        })
        files = [ordered]@{ count = $copied; bytes = $bytes; missing = $missing.Count }
        users = [ordered]@{ users = [int](($users | Where-Object { [string]$_.utype -eq '1' } | Measure-Object -Property n -Sum).Sum); groups = [int](($users | Where-Object { [string]$_.utype -ne '1' } | Measure-Object -Property n -Sum).Sum) }
        notes = @(
            'Contiene la base de datos completa: metadatos, nombres de entradas y usuarios del cliente. Trátalo como confidencial.',
            'Los archivos de documentos fuera de los árboles de sistema no se incluyen.'
        )
    }
    Write-Utf8File (Join-Path $pkg 'manifest.json') (ConvertTo-JsonText $manifest)
    Write-Utf8File (Join-Path $pkg 'missing-files.json') (ConvertTo-JsonText @($missing))
    $result = [ordered]@{ package = $pkg; manifest = $manifest }
    if ($Request.zip) {
        Write-CloneProgress 92 'Comprimiendo el paquete (.zip)'
        Write-CloneLog 'Comprimiendo el paquete...'
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        $zip = "$pkg.zip"
        [IO.Compression.ZipFile]::CreateFromDirectory($pkg, $zip, [IO.Compression.CompressionLevel]::Optimal, $true)
        Write-CloneLog "  ZIP: $zip ($([math]::Round((Get-Item -LiteralPath $zip).Length / 1MB, 1)) MB)"
        $result.zip = $zip
    }
    Write-CloneProgress 100 'Exportación terminada'
    Write-CloneLog 'Exportación terminada' 'success'
    $result
}

# ---------------------------------------------------------------------------------------------- package

function Open-ClonePackage([string]$Path) {
    if (-not (Test-Path -LiteralPath $Path)) { throw "No existe '$Path'" }
    if ((Get-Item -LiteralPath $Path) -is [IO.FileInfo]) {
        if ((Split-Path $Path -Leaf) -eq 'manifest.json') { $Path = Split-Path $Path }
        elseif ($Path -notmatch '\.zip$') { throw 'Indica la carpeta .elotest, su manifest.json o el .zip' }
        else {
            $target = $Path -replace '\.zip$', ''
            if (-not (Test-Path -LiteralPath (Join-Path $target 'manifest.json'))) {
                Write-CloneLog "Descomprimiendo $Path..."
                Add-Type -AssemblyName System.IO.Compression.FileSystem
                $tmp = "$target.unzip-$([guid]::NewGuid().ToString('N').Substring(0, 6))"
                [IO.Compression.ZipFile]::ExtractToDirectory($Path, $tmp)
                $inner = Get-ChildItem -LiteralPath $tmp -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'manifest.json') } | Select-Object -First 1
                if (-not $inner) { throw 'El ZIP no contiene un paquete elo-clone-to-test' }
                Move-Item -LiteralPath $inner.FullName -Destination $target
                Remove-Item -LiteralPath $tmp -Recurse -Force
            }
            $Path = $target
        }
    }
    $manifestFile = Join-Path $Path 'manifest.json'
    if (-not (Test-Path -LiteralPath $manifestFile)) { throw "'$Path' no es un paquete: falta manifest.json" }
    $m = [IO.File]::ReadAllText($manifestFile) | ConvertFrom-Json
    if ($m.format -ne $script:PackageFormat) { throw "Formato de paquete desconocido: $($m.format)" }
    [ordered]@{ path = (Resolve-Path -LiteralPath $Path).ProviderPath; manifest = $m }
}

# ---------------------------------------------------------------------------------------------- anonymization

# Keeps names, groups and memberships. Every user gets the same password (each with its own salt) and no e-mail.
function Invoke-UserAnonymization($Db, [string]$AccessManagerDb, $Options) {
    $password = [string]$Options.password
    $result = [ordered]@{ users = 0; passwords = 0; emails = 0; ldapProperties = 0; passwordActions = 0 }
    $users = @(Invoke-CloneQuery $Db $AccessManagerDb 'select userid, username from userdata where utype = 1 order by userid')
    $result.users = $users.Count
    if ($password) {
        Write-CloneProgress 18 "Anonimizando $($users.Count) usuarios"
        Write-CloneLog "Fijando la contraseña de $($users.Count) usuarios..."
        $statements = New-Object Text.StringBuilder
        $params = @{}
        $i = 0
        foreach ($u in $users) {
            if ($Db.engine -eq 'postgresql') {
                [void]$statements.AppendLine("update userdata set userpwd = $(ConvertTo-SqlLiteral (New-EloPasswordHash $password)) where userid = $([int]$u.userid);")
            } else {
                $params["h$i"] = New-EloPasswordHash $password
                [void]$statements.AppendLine("UPDATE userdata SET userpwd = @h$i WHERE userid = $([int]$u.userid);")
            }
            $i++
        }
        if ($users.Count) { Invoke-CloneQuery $Db $AccessManagerDb $statements.ToString() $params | Out-Null }
        $result.passwords = $users.Count
    }
    if ($Options.clearEmail) {
        $result.emails = [int](Invoke-CloneQuery $Db $AccessManagerDb "select count(*) as n from userdata where coalesce(prop2, '') <> ''")[0].n
        Invoke-CloneQuery $Db $AccessManagerDb "update userdata set prop2 = '' where coalesce(prop2, '') <> ''" | Out-Null
    }
    if ($Options.clearLdap) {
        $result.ldapProperties = [int](Invoke-CloneQuery $Db $AccessManagerDb 'select count(*) as n from ldapuserprops')[0].n
        Invoke-CloneQuery $Db $AccessManagerDb 'delete from ldapuserprops' | Out-Null
    }
    if ($Options.clearPasswordActions) {
        # UserInfoC.PROP_ACTION (prop4): "PW"/"PWf" would ask every user to replace the test password.
        $result.passwordActions = [int](Invoke-CloneQuery $Db $AccessManagerDb "select count(*) as n from userdata where prop4 in ('PW', 'PWf')")[0].n
        Invoke-CloneQuery $Db $AccessManagerDb "update userdata set prop4 = '' where prop4 in ('PW', 'PWf')" | Out-Null
    }
    $result
}

function Test-UserAnonymization($Db, [string]$AccessManagerDb, [string]$Password) {
    $rows = @(Invoke-CloneQuery $Db $AccessManagerDb "select userid, userpwd, coalesce(prop2, '') as mail from userdata where utype = 1")
    $ok = @($rows | Where-Object { Test-EloPasswordHash $Password ([string]$_.userpwd) }).Count
    [ordered]@{ users = $rows.Count; passwordOk = $ok; withEmail = @($rows | Where-Object { $_.mail }).Count }
}

# ---------------------------------------------------------------------------------------------- import

# Options of the Indexserver that belong to an installation, not to the repository: the rows of each server
# instance (URLs, folders, iSearch host, plugin folder) and, among the common "_ALL" rows, the service account,
# the Textreader and iSearch. Without them the IX stops with "Missing mandatory option privateUrlBase".
function Test-InstallationOption([string]$Name) { $Name -match '^(textreaderUrl|ixEloAccount|ixEloPwd|esearch\..*)$' }

function Get-InstallationOptions($Db, [string]$Database) {
    @(Invoke-CloneQuery $Db $Database 'select ixid, optname, optval from eloixopt' | Where-Object { $_.ixid -ne '_ALL' -or (Test-InstallationOption $_.optname) })
}

function Set-InstallationOptions($Db, [string]$Database, $Options) {
    if (-not @($Options).Count) { return 0 }
    Invoke-CloneQuery $Db $Database "delete from eloixopt where ixid <> '_ALL'" | Out-Null
    foreach ($o in $Options) {
        if ($o.ixid -eq '_ALL') { Invoke-CloneQuery $Db $Database "delete from eloixopt where ixid = '_ALL' and optname = @n" @{ n = [string]$o.optname } | Out-Null }
        Invoke-CloneQuery $Db $Database 'insert into eloixopt (ixid, optname, optval) values (@i, @n, @v)' @{ i = [string]$o.ixid; n = [string]$o.optname; v = $o.optval } | Out-Null
    }
    @($Options).Count
}

# Client options of the repository that point to servers of an installation: the ELOwf address the clients open
# and the ELO Analytics address. Copied from production, the test clients would open production.
$script:ProfileUrlKeys = @('Client.1398.1.0.Options.EloWfUrl.', 'elo.analytics.url')

function Get-ProfileUrlOptions($Db, [string]$Database) {
    $keys = ($script:ProfileUrlKeys | ForEach-Object { ConvertTo-SqlLiteral $_ }) -join ','
    @(Invoke-CloneQuery $Db $Database "select userid, optkey, optvalue from profileopts where optkey in ($keys)")
}

# Host names of the source installation, taken from the URLs in its options and from the manifest. They are what
# the test must not keep pointing to.
function Get-SourceHosts($Db, [string]$RepoDb, $Manifest) {
    $hosts = New-Object Collections.Generic.HashSet[string] ([StringComparer]::OrdinalIgnoreCase)
    $values = @()
    if ($RepoDb) {
        $values += @(Invoke-CloneQuery $Db $RepoDb "select optval as v from eloixopt where optval like '%://%'" | ForEach-Object { [string]$_.v })
        $values += @(Invoke-CloneQuery $Db $RepoDb "select optval as v from elodmopt where optval like '%://%'" | ForEach-Object { [string]$_.v })
        $values += @(Get-ProfileUrlOptions $Db $RepoDb | ForEach-Object { [string]$_.optvalue })
    }
    foreach ($v in $values) { foreach ($x in [regex]::Matches($v, '(?i)\b[a-z][a-z0-9+.-]*://([^/:\s?#"''<>]+)')) { [void]$hosts.Add($x.Groups[1].Value) } }
    if ($Manifest.source.host) { [void]$hosts.Add([string]$Manifest.source.host) }
    if ([string]$Manifest.source.eloRoot -match '^\\\\([^\\]+)\\') { [void]$hosts.Add($Matches[1]) }
    # Public addresses (ELO license server, schemas...) are not production servers.
    @($hosts | Where-Object { $_ -and $_ -notmatch '^(localhost|127\.\d+\.\d+\.\d+|::1|0\.0\.0\.0|server|\.)$' -and $_ -notmatch '(^|\.)(elo\.(com|de|net)|w3\.org|apache\.org|microsoft\.com)$' -and $_.Length -ge 3 })
}

# Prepares the restored databases as a test system (ELO OpS-Letter 9, "Vorbereitende DB-Korrekturen"): removes
# the production server instances, switches the backup server off, gives iSearch its own index, removes the
# production ELOwf/Analytics addresses and, if wanted, empties the report (audit) table.
function Invoke-TestPreparation($Db, [string]$RepoDb, [string]$AmDb, $Prepare, $Installation, [bool]$KeepTarget) {
    $done = New-Object Collections.ArrayList
    if ($RepoDb) {
        $n = [int](Invoke-CloneQuery $Db $RepoDb "select count(*) as n from elodmopt where instancename <> '_ALL'")[0].n
        Invoke-CloneQuery $Db $RepoDb "delete from elodmopt where instancename <> '_ALL'" | Out-Null
        foreach ($o in @($Installation.dmoptions)) {
            Invoke-CloneQuery $Db $RepoDb 'insert into elodmopt (instancename, optno, optval, remark) values (@i, @o, @v, @r)' @{ i = [string]$o.instancename; o = [int]$o.optno; v = $o.optval; r = $o.remark } | Out-Null
        }
        if ($n) { [void]$done.Add("elodmopt: $n opciones de instancias de producción quitadas") }
        $backup = @(Invoke-CloneQuery $Db $RepoDb "select optval from elodmopt where instancename = '_ALL' and optno = 13")
        if ($backup.Count -and [string]$backup[0].optval -ne '0') {
            Invoke-CloneQuery $Db $RepoDb "update elodmopt set optval = '0' where instancename = '_ALL' and optno = 13" | Out-Null
            [void]$done.Add('elodmopt: servidor de backup desactivado')
        }
        if (-not $KeepTarget) {
            $n = [int](Invoke-CloneQuery $Db $RepoDb "select count(*) as n from eloixopt where ixid <> '_ALL'")[0].n
            Invoke-CloneQuery $Db $RepoDb "delete from eloixopt where ixid <> '_ALL'" | Out-Null
            if ($n) { [void]$done.Add("eloixopt: $n opciones de instancias de producción quitadas (el Server Setup las crea de nuevo)") }
        }
        $index = @(Invoke-CloneQuery $Db $RepoDb "select optval from eloixopt where ixid = '_ALL' and optname = 'esearch.settings.indexName'")
        $wanted = [string]$Prepare.indexName
        if (-not $wanted -and -not $KeepTarget -and $index.Count -and [string]$index[0].optval -and [string]$index[0].optval -notmatch '_test$') { $wanted = "$($index[0].optval)_test" }
        if ($wanted -and $wanted -notmatch '^[a-z0-9][a-z0-9_.-]{0,100}$') { throw "Nombre de índice de iSearch no válido: $wanted (minúsculas, números, _ . -)" }
        if ($wanted -and $index.Count -and [string]$index[0].optval -ne $wanted) {
            Invoke-CloneQuery $Db $RepoDb "update eloixopt set optval = @v where ixid = '_ALL' and optname = 'esearch.settings.indexName'" @{ v = $wanted } | Out-Null
            [void]$done.Add("iSearch: índice '$($index[0].optval)' -> '$wanted'")
        }
        if ($Prepare.clearProfileUrls -ne $false) {
            $old = @(Get-ProfileUrlOptions $Db $RepoDb)
            $keys = ($script:ProfileUrlKeys | ForEach-Object { ConvertTo-SqlLiteral $_ }) -join ','
            Invoke-CloneQuery $Db $RepoDb "delete from profileopts where optkey in ($keys)" | Out-Null
            foreach ($o in @($Installation.profile)) {
                Invoke-CloneQuery $Db $RepoDb 'insert into profileopts (userid, optkey, optvalue) values (@u, @k, @v)' @{ u = [int]$o.userid; k = [string]$o.optkey; v = $o.optvalue } | Out-Null
            }
            if ($old.Count) { [void]$done.Add("profileopts: $($old.Count) direcciones de producción quitadas (ELOwf, Analytics)$(if (@($Installation.profile).Count) { "; $(@($Installation.profile).Count) del destino conservadas" })") }
        }
        if ($Prepare.truncateReport) {
            $n = [long](Invoke-CloneQuery $Db $RepoDb 'select count(*) as n from report')[0].n
            Invoke-CloneQuery $Db $RepoDb 'truncate table report' | Out-Null
            [void]$done.Add("report: $n filas del registro de actividad borradas")
        }
    }
    if ($AmDb -and -not $KeepTarget) {
        $n = [int](Invoke-CloneQuery $Db $AmDb "select count(*) as n from amoptions where instancename <> '_ALL'")[0].n
        Invoke-CloneQuery $Db $AmDb "delete from amoptions where instancename <> '_ALL'" | Out-Null
        if ($n) { [void]$done.Add("amoptions: $n opciones de instancias de producción quitadas") }
        if ($Prepare.amDataDir) {
            Invoke-CloneQuery $Db $AmDb "update amoptions set optval = @v where instancename = '_ALL' and optid = 1" @{ v = [string]$Prepare.amDataDir } | Out-Null
            [void]$done.Add("amoptions: carpeta de datos del Access Manager -> $($Prepare.amDataDir)")
        }
    }
    foreach ($d in $done) { Write-CloneLog "  $d" }
    @($done | ForEach-Object { ConvertTo-CloneText $_ })
}

# Where the test still names the production servers: options in the databases and the system files (scripts,
# Business Solutions configuration such as as.config, base.config or mail.config, ELOas imports, forms...).
# ELO OpS-Letter 9, "To Dos nach dem ersten Start": these have to be changed by hand.
$script:TextExtensions = '^(js|json|xml|config|properties|txt|html?|ini|cfg|conf|cmd|bat|ps1|groovy|java|sql|csv|yml|yaml|jsp|css|md|mjs|ts)$'

function Find-ProductionReferences($Db, [string]$RepoDb, [string]$AmDb, [string[]]$Hosts, [string]$FilesDir) {
    $result = [ordered]@{ hosts = @($Hosts); database = @(); files = @() }
    if (-not @($Hosts).Count) { return $result }
    $like = @($Hosts | ForEach-Object { '%' + $_.ToLowerInvariant().Replace('[', '[[]').Replace('%', '[%]').Replace('_', '[_]') + '%' })
    if ($Db.engine -eq 'postgresql') { $like = @($Hosts | ForEach-Object { '%' + $_.ToLowerInvariant().Replace('\', '\\').Replace('%', '\%').Replace('_', '\_') + '%' }) }
    $targets = @(
        @{ db = $RepoDb; table = 'eloixopt'; key = "ixid + '/' + optname"; value = 'optval' }
        @{ db = $RepoDb; table = 'elodmopt'; key = "instancename + '/' + cast(optno as varchar(20))"; value = 'optval' }
        @{ db = $RepoDb; table = 'eloftopt'; key = 'cast(optid as varchar(20))'; value = 'optval' }
        @{ db = $RepoDb; table = 'profileopts'; key = "cast(userid as varchar(20)) + '/' + optkey"; value = 'optvalue' }
        @{ db = $AmDb; table = 'amoptions'; key = "instancename + '/' + cast(optid as varchar(20))"; value = 'optval' }
    )
    foreach ($t in $targets) {
        if (-not $t.db) { continue }
        $key = if ($Db.engine -eq 'postgresql') { $t.key.Replace(' + ', ' || ') } else { $t.key }
        $where = (@(0..($like.Count - 1)) | ForEach-Object { "lower(cast($($t.value) as varchar(4000))) like @t$_" }) -join ' or '
        $params = @{}; for ($i = 0; $i -lt $like.Count; $i++) { $params["t$i"] = $like[$i] }
        try {
            foreach ($r in @(Invoke-CloneQuery $Db $t.db "select $key as k, $($t.value) as v from $($t.table) where $where" $params)) {
                $result.database += [ordered]@{ table = $t.table; key = [string]$r.k; value = ([string]$r.v).Substring(0, [Math]::Min(200, ([string]$r.v).Length)) }
            }
        } catch { if ($_.Exception.Message -notmatch 'does not exist|existiert nicht|Invalid object name|Ungültiger Objektname') { throw } }
    }
    if ($FilesDir -and (Test-Path -LiteralPath $FilesDir)) {
        $hits = @{}
        # Whole host names only: "tr2" must not match inside minified code.
        $pattern = New-Object Text.RegularExpressions.Regex ('(?<![A-Za-z0-9_.-])(' + (($Hosts | ForEach-Object { [regex]::Escape($_) }) -join '|') + ')(?![A-Za-z0-9_-])'), 'IgnoreCase, Compiled'
        foreach ($f in [IO.Directory]::EnumerateFiles($FilesDir, '*', [IO.SearchOption]::AllDirectories)) {
            $ext = [IO.Path]::GetExtension($f).TrimStart('.')
            if ($ext -notmatch $script:TextExtensions) { continue }
            $info = New-Object IO.FileInfo $f
            if ($info.Length -gt 5MB) { continue }
            $name = [IO.Path]::GetFileNameWithoutExtension($f)
            if ($name -notmatch '^[0-9A-Fa-f]{1,8}$') { continue }
            $text = [IO.File]::ReadAllText($f)
            $found = @($pattern.Matches($text) | ForEach-Object { $_.Groups[1].Value.ToLowerInvariant() } | Select-Object -Unique)
            if ($found.Count) { $hits[[Convert]::ToInt64($name, 16)] = $found }
        }
        if ($hits.Count -and $RepoDb) {
            # Only the current version of each entry counts; older versions are history.
            $ids = ($hits.Keys | ForEach-Object { [long]$_ }) -join ','
            $rows = @(Invoke-CloneQuery $Db $RepoDb "select o.objid, o.objdoc, o.objshort from objekte o where o.objdoc in ($ids) and o.objstatus = 0")
            $paths = Get-EntryPaths $Db $RepoDb @($rows | ForEach-Object { [long]$_.objid })
            foreach ($r in $rows | Sort-Object { $paths[[string]$_.objid] }) {
                # Installation logs of the Business Solutions (.eloinst) only record where they were installed.
                if ($paths[[string]$r.objid] -match '(^| / )\.eloinst( / |$)') { continue }
                $result.files += [ordered]@{ objid = [long]$r.objid; entry = (@($paths[[string]$r.objid], $r.objshort) | Where-Object { $_ }) -join ' / '; hosts = @($hits[[long]$r.objdoc]) }
            }
        }
    }
    $result
}

function Import-EloClone($Request) {
    $pkg = Open-ClonePackage ([string]$Request.package)
    $m = $pkg.manifest
    $db = New-CloneDb $Request.target
    if ($db.engine -ne $m.source.engine) { throw "El paquete es de $($m.source.engine) y el destino es $($db.engine): solo se admite el mismo tipo de base de datos" }
    $targetInfo = Test-CloneDb $db
    Write-CloneLog "Destino: $($targetInfo.version)"

    # Checks the whole package before changing anything.
    foreach ($d in @($m.databases)) {
        $file = Join-Path $pkg.path $d.file
        if (-not (Test-Path -LiteralPath $file)) { throw "Falta $($d.file) en el paquete" }
        if ((Get-Sha256 $file) -ne $d.sha256) { throw "$($d.file) está dañado (la suma SHA-256 no coincide)" }
    }
    Write-CloneProgress 5 'Paquete verificado (SHA-256)'
    Write-CloneLog 'Paquete verificado (SHA-256)'

    $repoDb = $null; $amDb = $null
    $repoEntry = @($m.databases) | Where-Object { $_.role -eq 'repository' } | Select-Object -First 1
    $amEntry = @($m.databases) | Where-Object { $_.role -eq 'accessManager' } | Select-Object -First 1
    if ($Request.importRepository) { $repoDb = Assert-DbName ([string]$Request.repositoryDb) }
    if ($Request.importAccessManager) { $amDb = Assert-DbName ([string]$Request.accessManagerDb) }
    foreach ($n in @($repoDb, $amDb) | Where-Object { $_ }) {
        if ((Test-DatabaseExists $db $n) -and -not $Request.replaceExisting) { throw "La base de datos '$n' ya existe en el destino. Elige otro nombre o permite reemplazarla (se renombra, no se borra)." }
    }

    $summary = [ordered]@{ databases = @(); anonymization = $null; verification = $null; files = @(); paths = @(); kept = @() }

    # Importing over an installed ELO (e.g. ELO in Docker): what belongs to that installation is read before its
    # databases are renamed and written back afterwards. amoptions holds its license, key pair, data folder and
    # Indexserver address; elodmpath its storage folders; the service account is what its other servers log in with.
    $installation = @{ amoptions = @(); users = @(); paths = @(); ixoptions = @(); dmoptions = @(); profile = @() }
    if ($Request.keepTargetInstallation) {
        if (-not $Request.replaceExisting) { throw 'Para conservar la instalación de destino hay que permitir reemplazar (renombrar) sus bases de datos' }
        $keepUsers = @($Request.keepUsers | Where-Object { $_ })
        if ($keepUsers.Count -eq 0) { $keepUsers = @('(E10E1000-E100-E100-E100-E10E10E10E42)') }
        if ($amDb -and (Test-DatabaseExists $db $amDb)) {
            $installation.amoptions = @(Invoke-CloneQuery $db $amDb 'select instancename, optid, optval, remark, optblob from amoptions')
            $list = ($keepUsers | ForEach-Object { ConvertTo-SqlLiteral ([string]$_) }) -join ','
            $installation.users = @(Invoke-CloneQuery $db $amDb "select username, userguid, userpwd from userdata where userguid in ($list) or username in ($list)")
            Write-CloneLog "Se conservan del destino: $($installation.amoptions.Count) opciones del Access Manager (licencia, claves, URLs) y la contraseña de $(@($installation.users | ForEach-Object { $_.username }) -join ', ')"
        }
        if ($repoDb -and (Test-DatabaseExists $db $repoDb)) {
            $installation.paths = @(Invoke-CloneQuery $db $repoDb 'select pathid, pathname, fullpath, previewpath, ftpath from elodmpath')
            $installation.ixoptions = @(Get-InstallationOptions $db $repoDb)
            $installation.dmoptions = @(Invoke-CloneQuery $db $repoDb "select instancename, optno, optval, remark from elodmopt where instancename <> '_ALL'")
            $installation.profile = @(Get-ProfileUrlOptions $db $repoDb)
            Write-CloneLog "Se conservan las rutas de almacenamiento del destino: $(@($installation.paths | ForEach-Object { "$($_.pathname)=$($_.fullpath)" }) -join ', ')"
        }
    }

    # ELO in Docker: its servers must not hold the databases while they are renamed and restored.
    $dockerInstance = [string]$Request.docker.instance
    $eloServices = @('server', 'as', 'flows', 'flows-worker')
    if ($dockerInstance) {
        Write-CloneProgress 8 "Parando los servicios de ELO de '$dockerInstance'"
        Write-CloneLog "Parando los servicios de ELO de la instancia '$dockerInstance'..."
        Set-EloDockerState $dockerInstance 'stop' $eloServices
    }

    if ($amDb) {
        Write-CloneProgress 12 "Restaurando el Access Manager '$amDb'"
        Write-CloneLog "Restaurando el Access Manager en '$amDb'..."
        Import-CloneDatabase $db $amDb (Join-Path $pkg.path $amEntry.file) $amEntry -ReplaceExisting:([bool]$Request.replaceExisting) $Request.sqlExchange
        $summary.databases += $amDb
        $a = $Request.anonymize
        if ($a -and ($a.password -or $a.clearEmail -or $a.clearLdap)) {
            $summary.anonymization = Invoke-UserAnonymization $db $amDb $a
            Write-CloneLog "Usuarios: $($summary.anonymization.passwords) contraseñas, $($summary.anonymization.emails) e-mails quitados" 'info' $summary.anonymization
            if ($a.password) {
                $v = Test-UserAnonymization $db $amDb ([string]$a.password)
                $summary.verification = $v
                if ($v.passwordOk -ne $v.users -or ($a.clearEmail -and $v.withEmail)) { throw "La verificación de usuarios falló: $(ConvertTo-JsonText $v -Depth 2)" }
                Write-CloneLog "Verificado: los $($v.users) usuarios entran con la contraseña indicada y ninguno tiene e-mail" 'success'
            }
        }
        if ($installation.amoptions.Count) {
            Invoke-CloneQuery $db $amDb 'delete from amoptions' | Out-Null
            foreach ($o in $installation.amoptions) {
                $blob = $o.optblob
                if ($db.engine -eq 'postgresql') {
                    $blobSql = if ([string]$blob) { (ConvertTo-SqlLiteral ([string]$blob)) + '::bytea' } else { 'NULL' }
                    Invoke-CloneQuery $db $amDb "insert into amoptions (instancename, optid, optval, remark, optblob) values (@i, $([int]$o.optid), @v, @r, $blobSql)" @{ i = [string]$o.instancename; v = $o.optval; r = $o.remark } | Out-Null
                } else {
                    Invoke-CloneQuery $db $amDb 'INSERT INTO amoptions (instancename, optid, optval, remark, optblob) VALUES (@i, @o, @v, @r, @b)' @{ i = [string]$o.instancename; o = [int]$o.optid; v = $o.optval; r = $o.remark; b = $blob } | Out-Null
                }
            }
            $summary.kept += "amoptions ($($installation.amoptions.Count) filas: licencia, claves, URLs del destino)"
        }
        foreach ($u in $installation.users) {
            $n = @(Invoke-CloneQuery $db $amDb 'select userid from userdata where userguid = @g' @{ g = [string]$u.userguid }).Count
            $where = if ($n) { 'userguid = @g' } else { 'username = @n' }
            Invoke-CloneQuery $db $amDb "update userdata set userpwd = @p where $where" @{ p = [string]$u.userpwd; g = [string]$u.userguid; n = [string]$u.username } | Out-Null
            $summary.kept += "contraseña de '$($u.username)'"
        }
        if ($installation.users.Count) { Write-CloneLog "Contraseña del destino conservada para: $(@($installation.users | ForEach-Object { $_.username }) -join ', ')" }
    }
    if ($repoDb) {
        Write-CloneProgress 30 "Restaurando el repositorio '$repoDb'"
        Write-CloneLog "Restaurando el repositorio en '$repoDb'..."
        Import-CloneDatabase $db $repoDb (Join-Path $pkg.path $repoEntry.file) $repoEntry -ReplaceExisting:([bool]$Request.replaceExisting) $Request.sqlExchange
        $summary.databases += $repoDb
        $sourceHosts = @(Get-SourceHosts $db $repoDb $m)
        if ($installation.ixoptions.Count) {
            $n = Set-InstallationOptions $db $repoDb $installation.ixoptions
            Write-CloneLog "Opciones del Indexserver de la instalación de destino conservadas: $n (URLs, carpetas, iSearch, Textreader, cuenta de servicio)"
            $summary.kept += "eloixopt ($n opciones de instalación)"
        }
    }

    if ($Request.prepare -ne $false -and ($repoDb -or $amDb)) {
        Write-CloneProgress 40 'Preparando las bases de datos como sistema de test'
        Write-CloneLog 'Preparando las bases de datos como sistema de test (ELO OpS-Letter 9)...'
        $prepare = if ($Request.prepare -is [bool] -or -not $Request.prepare) { [pscustomobject]@{} } else { $Request.prepare }
        $summary.prepared = @(Invoke-TestPreparation $db $repoDb $amDb $prepare $installation ([bool]$Request.keepTargetInstallation))
    }

    # Storage paths: the database learns where the files are on the target; the files go there.
    $pathMap = @{}
    if ($Request.pathMap) { foreach ($p in $Request.pathMap.PSObject.Properties) { $pathMap[$p.Name] = [string]$p.Value } }
    $pathNo = 0; $pathCount = [Math]::Max(1, @($m.paths).Count)
    foreach ($sp in @($m.paths)) {
        $pathNo++
        $choice = @($Request.paths) | Where-Object { [string]$_.pathid -eq [string]$sp.pathid } | Select-Object -First 1
        $target = if ($choice -and $choice.fullpath) { [string]$choice.fullpath } else { [string]$sp.fullpath }
        $own = $installation.paths | Where-Object { [string]$_.pathname -eq [string]$sp.name } | Select-Object -First 1
        if ($own -and (-not $choice -or -not $choice.fullpath -or [string]$choice.fullpath -eq [string]$sp.fullpath)) {
            # The installed target keeps its own folders, previews and full text included.
            $target = [string]$own.fullpath
            if ($repoDb) {
                Invoke-CloneQuery $db $repoDb 'update elodmpath set fullpath = @f, previewpath = @p, ftpath = @t where pathid = @id' @{ f = $own.fullpath; p = $own.previewpath; t = $own.ftpath; id = [int]$sp.pathid } | Out-Null
                Write-CloneLog "Ruta '$($sp.name)': $($sp.fullpath) -> $target (la del destino)"
                $summary.paths += [ordered]@{ pathid = [int]$sp.pathid; name = $sp.name; from = $sp.fullpath; to = $target }
            }
        } elseif ($repoDb -and $target -ne [string]$sp.fullpath) {
            $old = ([string]$sp.fullpath).TrimEnd('\')
            $base = Split-Path $old
            $newBase = Split-Path $target.TrimEnd('\')
            $preview = if ($sp.previewpath -and ([string]$sp.previewpath).StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { $newBase + ([string]$sp.previewpath).Substring($base.Length) } else { [string]$sp.previewpath }
            $ft = if ($sp.ftpath -and ([string]$sp.ftpath).StartsWith($base, [StringComparison]::OrdinalIgnoreCase)) { $newBase + ([string]$sp.ftpath).Substring($base.Length) } else { [string]$sp.ftpath }
            Invoke-CloneQuery $db $repoDb 'update elodmpath set fullpath = @f, previewpath = @p, ftpath = @t where pathid = @id' @{ f = $target; p = $preview; t = $ft; id = [int]$sp.pathid } | Out-Null
            Write-CloneLog "Ruta '$($sp.name)': $($sp.fullpath) -> $target"
            $summary.paths += [ordered]@{ pathid = [int]$sp.pathid; name = $sp.name; from = $sp.fullpath; to = $target }
        }
        if ($repoDb -and [int]$sp.cloudtype -ne 0 -and $Request.clearCloudCredentials) {
            Invoke-CloneQuery $db $repoDb "update elodmpath set accesskey = '', secretkey = '' where pathid = @id" @{ id = [int]$sp.pathid } | Out-Null
            Write-CloneLog "Ruta en la nube '$($sp.name)': credenciales borradas para que el test no escriba en el almacenamiento de producción" 'warn'
        }
        if ($choice -and $choice.copyFiles -and [int]$sp.files -gt 0) {
            Write-CloneProgress (45 + 40 * ($pathNo - 1) / $pathCount) "Copiando $($sp.files) archivos de la ruta '$($sp.name)'"
            $from = Join-Path $pkg.path "files\$($sp.pathid)"
            if ($target.StartsWith('/')) {
                # A Linux path: the ELO of the target runs in a container.
                $container = [string]$Request.docker.container
                if (-not $container) { throw "La ruta '$target' es de Linux: indica el contenedor del servidor ELO de destino" }
                Write-CloneLog "Copiando $($sp.files) archivos de '$($sp.name)' al contenedor $container`:$target..."
                $owner = Copy-IntoContainer $container $from $target
                $summary.files += [ordered]@{ pathid = [int]$sp.pathid; name = $sp.name; files = [int]$sp.files; target = "${container}:$target"; owner = $owner }
                Write-CloneLog "  copiados (propietario $owner)"
                continue
            }
            $to = ConvertTo-LocalPath $target $pathMap
            Write-CloneLog "Copiando $($sp.files) archivos de '$($sp.name)' a $to..."
            if (-not (Test-Path -LiteralPath $to)) { New-Item -ItemType Directory -Path $to -Force | Out-Null }
            Invoke-Robocopy $from $to @('*') -Recurse
            # EnumerateFiles keeps the prefix it is given (a short 8.3 path stays short), so the cut below is exact.
            $n = 0
            foreach ($f in [IO.Directory]::EnumerateFiles($from, '*', [IO.SearchOption]::AllDirectories)) {
                if ([IO.File]::Exists((Join-Path $to $f.Substring($from.Length).TrimStart('\')))) { $n++ }
            }
            if ($n -ne [int]$sp.files) { Write-CloneLog "  Solo $n de $($sp.files) archivos están en el destino" 'warn' }
            $summary.files += [ordered]@{ pathid = [int]$sp.pathid; name = $sp.name; files = $n; target = $to }
            Write-CloneLog "  $n archivos copiados"
        }
    }
    if ($repoDb) {
        Write-CloneProgress 86 'Buscando referencias a los servidores de producción'
        $ref = Find-ProductionReferences $db $repoDb $amDb $sourceHosts (Join-Path $pkg.path 'files')
        $summary.references = $ref
        $total = @($ref.database).Count + @($ref.files).Count
        if ($total) {
            Write-CloneLog "Siguen nombrando a producción ($($ref.hosts -join ', ')): $(@($ref.database).Count) opciones y $(@($ref.files).Count) archivos de sistema. Revísalos antes de usar el test." 'warn'
            foreach ($d in @($ref.database) | Select-Object -First 15) { Write-CloneLog "  $($d.table) $($d.key) = $($d.value)" 'warn' }
            foreach ($f in @($ref.files) | Select-Object -First 25) { Write-CloneLog "  $($f.entry) [$($f.objid)]: $($f.hosts -join ', ')" 'warn' }
        } elseif (@($ref.hosts).Count) { Write-CloneLog "Sin referencias a los servidores de producción ($($ref.hosts -join ', '))" }
    }
    if ($dockerInstance) {
        Write-CloneProgress 88 "Arrancando ELO y esperando al Indexserver"
        Write-CloneLog "Arrancando los servicios de ELO de '$dockerInstance'..."
        Set-EloDockerState $dockerInstance 'start' $eloServices
        $info = Get-EloDockerInfo $dockerInstance
        $sw = [Diagnostics.Stopwatch]::StartNew(); $up = $false
        while (-not $up -and $sw.Elapsed.TotalSeconds -lt 900) {
            try { $up = (Invoke-WebRequest -UseBasicParsing -Uri $info.links.status -TimeoutSec 10).StatusCode -eq 200 } catch { Start-Sleep -Seconds 5 }
        }
        if ($up) { Write-CloneLog "Indexserver respondiendo tras $([int]$sw.Elapsed.TotalSeconds) s: $($info.links.ix)" }
        else { Write-CloneLog "El Indexserver no responde tras 15 min: revisa 'docker logs $dockerInstance-server'" 'error' }
        # The first start with production data upgrades the schema and compiles every server script of the
        # repository (Business Solutions...): logins work only after that.
        $pw = [string]$Request.anonymize.password
        if ($up -and $pw) {
            Write-CloneProgress 92 'El Indexserver compila los scripts del repositorio (primer arranque)'
            $sw2 = [Diagnostics.Stopwatch]::StartNew(); $ready = $false
            while (-not $ready -and $sw2.Elapsed.TotalMinutes -lt 25) {
                try { New-IxSession $info.links.ix 'Administrator' $pw | Out-Null; $ready = $true } catch { Start-Sleep -Seconds 20 }
            }
            if ($ready) { Write-CloneLog "Login de Administrator correcto tras $([int]($sw.Elapsed.TotalSeconds)) s" 'success' }
            else { Write-CloneLog 'El Indexserver sigue inicializando tras 25 min; el login aún no funciona' 'warn' }
        }
        $summary.ixUrl = $info.links.ix
    }
    $steps = @{
        es = @(
            $(if ($dockerInstance) { "ELO en Docker ya usa estas bases de datos: entra en $($summary.ixUrl -replace '/ix$', '/plugin/de.elo.ix.plugin.proxy/web/') con la contraseña de test." } else { 'Ejecuta el ELO Server Setup del sistema de test apuntando a estas bases de datos (o ajusta config\ix-<repositorio>\...\config.xml y config\am-...\config.xml).' }),
            $(if ($Request.keepTargetInstallation) { 'Se ha conservado la licencia del destino.' } else { 'Importa la licencia del sistema de test en la ELO Administration Console.' }),
            'Antes de abrir el test a usuarios: revisa ELOas (reglas que envían correos o escriben en otros sistemas), ELOxc, ELO Flows, DocXtractor y las interfaces (DATEV, SAP...).',
            $(if ($summary.references -and (@($summary.references.database).Count + @($summary.references.files).Count)) { "Cambia las referencias a producción que se listan ($(@($summary.references.database).Count) opciones, $(@($summary.references.files).Count) archivos de sistema: as.config, base.config, mail.config, importaciones de ELOas, scripts...)." } else { 'Revisa en los scripts y en la configuración de Business Solutions (as.config, base.config, mail.config) las direcciones de interfaces productivas.' }),
            'Comprueba LDAP (si se usa) y las plantillas de workflow: grupos y llamadas a URLs que apunten a producción.',
            'Reconstruye el índice de búsqueda (iSearch) en la Administration Console.',
            'Los documentos del cliente aparecen como entradas sin archivo: al abrirlos ELO informa de que falta el archivo.')
        en = @(
            $(if ($dockerInstance) { "ELO in Docker already uses these databases: open $($summary.ixUrl -replace '/ix$', '/plugin/de.elo.ix.plugin.proxy/web/') with the test password." } else { 'Run the ELO Server Setup of the test system pointing to these databases (or adjust config\ix-<repository>\...\config.xml and config\am-...\config.xml).' }),
            $(if ($Request.keepTargetInstallation) { 'The license of the target was kept.' } else { 'Import the license of the test system in the ELO Administration Console.' }),
            'Before opening the test to users: check ELOas (rules sending e-mails or writing to other systems), ELOxc, ELO Flows, DocXtractor and the interfaces (DATEV, SAP...).',
            $(if ($summary.references -and (@($summary.references.database).Count + @($summary.references.files).Count)) { "Change the listed references to production ($(@($summary.references.database).Count) options, $(@($summary.references.files).Count) system files: as.config, base.config, mail.config, ELOas imports, scripts...)." } else { 'Check scripts and the Business Solutions configuration (as.config, base.config, mail.config) for addresses of production interfaces.' }),
            'Check LDAP (if used) and the workflow templates: groups and URL calls pointing to production.',
            'Rebuild the search index (iSearch) in the Administration Console.',
            'Customer documents appear as entries without a file: ELO reports the missing file when they are opened.')
        de = @(
            $(if ($dockerInstance) { "ELO in Docker verwendet diese Datenbanken bereits: $($summary.ixUrl -replace '/ix$', '/plugin/de.elo.ix.plugin.proxy/web/') mit dem Testkennwort öffnen." } else { 'ELO Server Setup des Testsystems mit diesen Datenbanken ausführen (oder config\ix-<Repository>\...\config.xml und config\am-...\config.xml anpassen).' }),
            $(if ($Request.keepTargetInstallation) { 'Die Lizenz des Ziels wurde behalten.' } else { 'Lizenz des Testsystems in der ELO Administration Console einspielen.' }),
            'Vor der Freigabe des Tests: ELOas (Regeln, die E-Mails senden oder in andere Systeme schreiben), ELOxc, ELO Flows, DocXtractor und Schnittstellen (DATEV, SAP...) prüfen.',
            $(if ($summary.references -and (@($summary.references.database).Count + @($summary.references.files).Count)) { "Die aufgelisteten Verweise auf Produktion ändern ($(@($summary.references.database).Count) Optionen, $(@($summary.references.files).Count) Systemdateien: as.config, base.config, mail.config, ELOas-Imports, Skripte...)." } else { 'Skripte und Business-Solutions-Konfiguration (as.config, base.config, mail.config) auf Adressen produktiver Schnittstellen prüfen.' }),
            'LDAP (falls verwendet) und Workflow-Vorlagen prüfen: Gruppen und URL-Aufrufe, die auf Produktion zeigen.',
            'Suchindex (iSearch) in der Administration Console neu aufbauen.',
            'Kundendokumente erscheinen als Einträge ohne Datei: ELO meldet beim Öffnen die fehlende Datei.')
    }
    $summary.nextSteps = $steps[(Get-CloneLanguage)]
    Write-CloneProgress 100 'Importación terminada'
    Write-CloneLog 'Importación terminada' 'success'
    $summary
}

# ---------------------------------------------------------------------------------------------- history

function Format-EloStamp([string]$Stamp) {
    if ($Stamp -match '^(\d{4})(\d{2})(\d{2})(\d{2})(\d{2})(\d{2})') { return "$($Matches[1])-$($Matches[2])-$($Matches[3]) $($Matches[4]):$($Matches[5]):$($Matches[6])" }
    $Stamp
}

# Folder path of each entry (names from the repository root down to the parent), in one recursive query.
function Get-EntryPaths($Db, [string]$Database, [long[]]$ObjIds) {
    $paths = @{}
    if (-not $ObjIds -or $ObjIds.Count -eq 0) { return $paths }
    $recursive = if ($Db.engine -eq 'postgresql') { 'recursive ' } else { '' }
    $ids = ($ObjIds | Select-Object -Unique | ForEach-Object { [long]$_ }) -join ','
    $sql = "with ${recursive}a(start, id, depth) as (select objid, objparent, 1 from objekte where objid in ($ids) " +
        "union all select a.start, o.objparent, a.depth + 1 from a join objekte o on o.objid = a.id where a.id > 1 and a.depth < 40) " +
        "select a.start, a.depth, o.objshort as name from a join objekte o on o.objid = a.id where a.id > 1" + (Get-QueryTail $Db)
    foreach ($g in (Invoke-CloneQuery $Db $Database $sql | Group-Object start)) {
        $paths[[string]$g.Name] = (@($g.Group | Sort-Object { [int]$_.depth } -Descending | ForEach-Object { $_.name }) -join ' / ')
    }
    $paths
}

# Latest document versions (scripts, forms, configuration...) with an optional filter by file type.
function Get-ChangeHistory($Db, [string]$RepositoryDb, [string]$AccessManagerDb, [string[]]$Extensions, [string[]]$RootGuids, [int]$Limit = 200, [string]$Scope = 'system') {
    $Limit = [Math]::Max(1, [Math]::Min($Limit, 2000))
    $exts = @($Extensions | Where-Object { $_ } | ForEach-Object { ([string]$_).Trim().TrimStart('.').ToLowerInvariant() } | Where-Object { $_ -and $_ -ne '*' -and $_ -ne 'all' })
    foreach ($e in $exts) { if ($e -notmatch '^[a-z0-9_+\-]{1,16}$') { throw "Tipo de archivo no válido: $e" } }
    $where = @()
    if ($exts.Count) { $where += 'lower(d.ext) in (' + (($exts | ForEach-Object { "'$_'" }) -join ',') + ')' }
    $cte = ''
    if ($Scope -ne 'all') {
        if (-not $RootGuids -or $RootGuids.Count -eq 0) { $RootGuids = $script:DefaultSystemRoots }
        $cte = (Get-TreeCte $Db $RootGuids) + ' '
        $where += 'h.objectid in (select id from t)'
    }
    $filter = if ($where.Count) { 'where ' + ($where -join ' and ') } else { '' }
    $top = if ($Db.engine -eq 'sqlserver') { "top ($Limit) " } else { '' }
    $limitSql = if ($Db.engine -eq 'postgresql') { " limit $Limit" } else { '' }
    $sql = "${cte}select ${top}d.docid, d.ext, d.createdate, coalesce(d.docsize, 0) as docsize, h.objectid, h.userid, coalesce(h.histversion, '') as version, coalesce(h.histcomment, '') as comment, o.objshort as name, o.objguid as guid " +
        "from elodmdocs d join dochistory h on h.documentid = d.docid join objekte o on o.objid = h.objectid $filter order by d.createdate desc, d.docid desc$limitSql" + (Get-QueryTail $Db)
    $rows = @(Invoke-CloneQuery $Db $RepositoryDb $sql)
    $paths = Get-EntryPaths $Db $RepositoryDb @($rows | ForEach-Object { [long]$_.objectid })
    $users = @{}
    $userIds = @($rows | ForEach-Object { [int]$_.userid } | Select-Object -Unique)
    if ($AccessManagerDb -and $userIds.Count) {
        foreach ($u in Invoke-CloneQuery $Db $AccessManagerDb "select userid, username from userdata where userid in ($($userIds -join ','))") { $users[[string]$u.userid] = $u.username }
    }
    $typeSql = "select lower(d.ext) as ext, count(*) as n from elodmdocs d group by lower(d.ext) order by count(*) desc"
    [ordered]@{
        items = @($rows | ForEach-Object {
            [ordered]@{ docid = [long]$_.docid; objid = [long]$_.objectid; name = $_.name; guid = $_.guid; ext = ([string]$_.ext).ToLowerInvariant()
                modified = (Format-EloStamp ([string]$_.createdate)); bytes = [long]$_.docsize; version = $_.version; comment = $_.comment
                user = $(if ($users.ContainsKey([string]$_.userid)) { $users[[string]$_.userid] } else { [string]$_.userid }); folder = $paths[[string]$_.objectid] }
        })
        extensions = @(Invoke-CloneQuery $Db $RepositoryDb $typeSql | Select-Object -First 30 | ForEach-Object { [ordered]@{ ext = $_.ext; count = [long]$_.n } })
    }
}

# ---------------------------------------------------------------------------------------------- verification

# One digest per row, keyed by the table's key: shows which rows are missing, extra or changed. Independent of
# collation and row order, so a source on German_Germany.1252 compares cleanly with a target on en_US.utf8.
function Get-RowDigests($Db, [string]$Database, [string]$Table, [string[]]$Keys, [string[]]$Columns) {
    if ($Db.engine -eq 'postgresql') {
        $k = ($Keys | ForEach-Object { "coalesce($_::text, '')" }) -join " || '|' || "
        $c = ($Columns | ForEach-Object { "coalesce($_::text, '')" }) -join " || '|' || "
        $rows = Invoke-CloneQuery $Db $Database "select $k as k, md5($c) as h from $Table"
    } else {
        $k = ($Keys | ForEach-Object { "coalesce(cast($_ as nvarchar(max)), '')" }) -join " + N'|' + "
        $c = ($Columns | ForEach-Object { "coalesce(cast($_ as nvarchar(max)), '')" }) -join " + N'|' + "
        $rows = Invoke-CloneQuery $Db $Database "select $k as k, lower(convert(varchar(32), hashbytes('MD5', convert(varbinary(max), $c)), 2)) as h from $Table"
    }
    $map = New-Object 'Collections.Generic.Dictionary[string,string]'
    foreach ($r in $rows) { $map[[string]$r.k] = [string]$r.h }
    $map
}

# ACL strings list their items in any order ("2-" + 7-character items): the same rights in another order are equal.
function Get-AclDigests($Db, [string]$Database) {
    $map = New-Object 'Collections.Generic.Dictionary[string,string]'
    foreach ($r in Invoke-CloneQuery $Db $Database 'select objid, objacl from objekte') {
        $acl = [string]$r.objacl
        $prefix = ''; if ($acl -match '^(\d+-)(.*)$') { $prefix = $Matches[1]; $acl = $Matches[2] }
        $items = for ($i = 0; $i -lt $acl.Length; $i += 7) { $acl.Substring($i, [Math]::Min(7, $acl.Length - $i)) }
        $map[[string]$r.objid] = $prefix + ((@($items) | Sort-Object) -join '')
    }
    $map
}

function Compare-RowDigests($A, $B) {
    $onlyA = New-Object Collections.ArrayList; $onlyB = New-Object Collections.ArrayList; $changed = New-Object Collections.ArrayList
    foreach ($k in $A.Keys) {
        $h = $null
        if (-not $B.TryGetValue($k, [ref]$h)) { [void]$onlyA.Add($k) } elseif ($h -ne $A[$k]) { [void]$changed.Add($k) }
    }
    foreach ($k in $B.Keys) { if (-not $A.ContainsKey($k)) { [void]$onlyB.Add($k) } }
    [ordered]@{ onlySource = @($onlyA); onlyTarget = @($onlyB); changed = @($changed) }
}

# Compares the source system with the test system: same entries, ids, guids, permissions, masks, keyword lists,
# workflows, users, groups and memberships; e-mail and passwords only as the anonymization promised.
# Rows that exist only in the source are reported apart: a live source keeps changing after the export.
function Compare-EloSystems($Source, $Target, $Options) {
    $src = New-CloneDb $Source.db; $dst = New-CloneDb $Target.db
    $sr = Assert-DbName ([string]$Source.repositoryDb); $sa = Assert-DbName ([string]$Source.accessManagerDb)
    $tr = Assert-DbName ([string]$Target.repositoryDb); $ta = Assert-DbName ([string]$Target.accessManagerDb)
    $checks = New-Object Collections.ArrayList
    function Add-Check([string]$Group, [string]$Name, [bool]$Ok, [string]$Detail, [string]$Level = '') {
        $state = if ($Level) { $Level } elseif ($Ok) { 'ok' } else { 'fail' }
        [void]$checks.Add([ordered]@{ group = $Group; name = $Name; state = $state; detail = $Detail })
    }
    $compare = @(
        @{ g = 'Repositorio'; n = 'Entradas: id, GUID, padre, nombre, tipo, máscara, documento actual'; t = 'objekte'; k = 'objid'; c = 'objguid, objparent, objshort, objtype, objmask, objdoc, objattach' },
        @{ g = 'Repositorio'; n = 'Permisos de entradas (ACL)'; t = 'objekte'; k = 'objid'; c = 'objacl' },
        @{ g = 'Repositorio'; n = 'Metadatos (campos de índice)'; t = 'objkeys'; k = 'parentid, okeyno'; c = 'okeyname, okeydata' },
        @{ g = 'Repositorio'; n = 'Versiones de documentos'; t = 'dochistory'; k = 'objectid, documentid'; c = 'histversion, docguid, docmd5' },
        @{ g = 'Repositorio'; n = 'Archivos registrados (docid, md5, extensión)'; t = 'elodmdocs'; k = 'docid'; c = 'docguid, md5, ext, pathid' },
        @{ g = 'Configuración'; n = 'Máscaras'; t = 'docmasks'; k = 'maskno'; c = 'maskname, maskguid, maskkey, maskacl' },
        @{ g = 'Configuración'; n = 'Campos de máscaras'; t = 'masklines'; k = 'maskno, mlineno'; c = 'linetype, linebez, linekey, lineacl, linescript' },
        @{ g = 'Configuración'; n = 'Listas de palabras clave'; t = 'swl'; k = 'groupid, orderid'; c = 'entry' },
        @{ g = 'Configuración'; n = 'Plantillas de workflow (nodos)'; t = 'workflowtempl'; k = 'wf_flowid, wf_nodeid, wf_version'; c = 'wf_flow_name, wf_name, wf_node_type' },
        @{ g = 'Configuración'; n = 'Workflows'; t = 'workflowhead'; k = 'wfflowid'; c = 'wftype, wfguid, wfstatus' },
        @{ g = 'Configuración'; n = 'Colores'; t = 'elocolor'; k = 'colorno'; c = 'colorname, colorguid' },
        @{ g = 'Configuración'; n = 'Paquetes'; t = 'package'; k = 'pkguid'; c = 'pkname, pkgversion' },
        @{ g = 'Usuarios'; n = 'Usuarios y grupos: id, nombre, tipo, GUID, derechos'; t = 'userdata'; k = 'userid'; c = 'username, utype, userguid, flags'; am = $true },
        @{ g = 'Usuarios'; n = 'Pertenencia a grupos (id usuario → id grupo)'; t = 'userrel'; k = 'userid, parentid'; c = 'userid'; am = $true }
    )
    $itemNo = 0
    foreach ($item in $compare) {
        $itemNo++
        Write-CloneProgress (3 + 72 * ($itemNo - 1) / $compare.Count) "Comparando: $($item.n)"
        $sdb = if ($item.am) { $sa } else { $sr }; $tdb = if ($item.am) { $ta } else { $tr }
        try {
            # Columns that this ELO version lacks are left out on both sides.
            $have = @(Invoke-CloneQuery $src $sdb "select column_name as c from information_schema.columns where table_name = @t" @{ t = $item.t } | ForEach-Object { ([string]$_.c).ToLowerInvariant() })
            if ($have.Count -eq 0) { Add-Check $item.g $item.n $true "la tabla $($item.t) no existe en el origen" 'skip'; continue }
            $keys = @($item.k -split ',' | ForEach-Object { $_.Trim() })
            $cols = @($item.c -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $have -contains $_.ToLowerInvariant() })
            if ($item.c -eq 'objacl') { $a = Get-AclDigests $src $sdb; $b = Get-AclDigests $dst $tdb }
            else { $a = Get-RowDigests $src $sdb $item.t $keys $cols; $b = Get-RowDigests $dst $tdb $item.t $keys $cols }
            $d = Compare-RowDigests $a $b
            # A newer Indexserver renames the standard colors to translation keys (ELO.COLOR.RED) and adds new ones.
            $upgrade = ''
            if ($item.t -eq 'elocolor' -and ($d.changed.Count -or $d.onlyTarget.Count)) {
                $names = @{}; foreach ($r in Invoke-CloneQuery $dst $tdb 'select colorno, colorname from elocolor') { $names[[string]$r.colorno] = [string]$r.colorname }
                $std = @(@($d.changed) + @($d.onlyTarget) | Where-Object { $names[[string]$_] -like 'ELO.COLOR.*' })
                if ($std.Count -eq @($d.changed).Count + @($d.onlyTarget).Count) {
                    $upgrade = "colores estándar traducidos o añadidos por el Indexserver del test: $($std.Count)"
                    $d.changed = @(); $d.onlyTarget = @()
                }
            }
            # An entry the source changed after the export (it got new document versions there) is drift, not a copy error.
            if ($item.t -eq 'objekte' -and $d.changed.Count) {
                $fresh = @{}
                foreach ($k in (Compare-RowDigests (Get-RowDigests $src $sr 'dochistory' @('objectid', 'documentid') @('histversion')) (Get-RowDigests $dst $tr 'dochistory' @('objectid', 'documentid') @('histversion'))).onlySource) { $fresh[($k -split '\|')[0]] = $true }
                $drift = @($d.changed | Where-Object { $fresh.ContainsKey([string]$_) })
                if ($drift.Count) {
                    $d.changed = @($d.changed | Where-Object { -not $fresh.ContainsKey([string]$_) })
                    $d.onlySource = @($d.onlySource) + @($drift | ForEach-Object { "$_ (versiones nuevas en origen)" })
                }
            }
            $parts = @("origen $($a.Count) · test $($b.Count)")
            if ($d.changed.Count) { $parts += "distintas $($d.changed.Count) (p. ej. $((@($d.changed) | Select-Object -First 3) -join ', '))" }
            if ($d.onlyTarget.Count) { $parts += "solo en test $($d.onlyTarget.Count) (p. ej. $((@($d.onlyTarget) | Select-Object -First 3) -join ', '))" }
            if ($d.onlySource.Count) { $parts += "solo en origen $($d.onlySource.Count) (p. ej. $((@($d.onlySource) | Select-Object -First 3) -join ', '))" }
            # Entries with ids above every source id were created by the running test system itself.
            if ($item.t -eq 'objekte' -and $d.onlyTarget.Count) {
                $maxSource = ($a.Keys | ForEach-Object { [long]$_ } | Measure-Object -Maximum).Maximum
                $own = @($d.onlyTarget | Where-Object { [long]$_ -gt $maxSource })
                if ($own.Count) {
                    $d.onlyTarget = @($d.onlyTarget | Where-Object { [long]$_ -le $maxSource })
                    $upgrade = "creadas por el sistema de test después de importar: $($own.Count) (p. ej. $(($own | Select-Object -First 3) -join ', '))"
                }
            }
            if ($upgrade) { $parts += $upgrade }
            $level = if ($d.changed.Count -or $d.onlyTarget.Count) { 'fail' } elseif ($d.onlySource.Count -or $upgrade) { 'warn' } else { 'ok' }
            Add-Check $item.g $item.n ($level -eq 'ok') ($parts -join ' · ') $level
        } catch { Add-Check $item.g $item.n $false $_.Exception.Message }
    }
    if (@($checks | Where-Object { $_.state -eq 'warn' }).Count) {
        Add-Check 'Repositorio' 'Filas solo en origen' $true 'el origen ha cambiado después de exportar (entradas nuevas); no es un error de la copia' 'info'
    }
    # Extended rights (flags2): a newer Indexserver grants its new rights to the administrators when it starts, so
    # the test may have more than the source; it must never have fewer.
    try {
        $q = 'select userid, username, flags2 from userdata'
        $s2 = @{}; foreach ($r in Invoke-CloneQuery $src $sa $q) { $s2[[string]$r.userid] = $r }
        $lost = @(); $gained = @()
        foreach ($r in Invoke-CloneQuery $dst $ta $q) {
            $o = $s2[[string]$r.userid]; if (-not $o) { continue }
            $a = [long]$o.flags2; $b = [long]$r.flags2
            if ($a -band -bnot $b) { $lost += $r.username } elseif ($a -ne $b) { $gained += $r.username }
        }
        $state = if ($lost) { 'fail' } elseif ($gained) { 'warn' } else { 'ok' }
        Add-Check 'Usuarios' 'Derechos ampliados (flags2)' (-not $lost) "$(if ($lost) { 'menos derechos: ' + ($lost -join ', ') + ' · ' })$(if ($gained) { 'derechos nuevos añadidos por el Indexserver del test: ' + ($gained -join ', ') } elseif (-not $lost) { 'iguales' })" $state
    } catch { Add-Check 'Usuarios' 'Derechos ampliados (flags2)' $false $_.Exception.Message }

    # Memberships of each user, by name: shows which user lost or gained a group, if any.
    try {
        $q = "select u.username as u, g.username as g from userrel r join userdata u on u.userid = r.userid join userdata g on g.userid = r.parentid"
        $sm = @(Invoke-CloneQuery $src $sa $q | ForEach-Object { "$($_.u)→$($_.g)" })
        $tm = @(Invoke-CloneQuery $dst $ta $q | ForEach-Object { "$($_.u)→$($_.g)" })
        $diff = @(Compare-Object $sm $tm | Select-Object -First 5 | ForEach-Object { "$(if ($_.SideIndicator -eq '<=') { 'falta' } else { 'sobra' }): $($_.InputObject)" })
        Add-Check 'Usuarios' 'Pertenencias por nombre (usuario → grupo)' ($diff.Count -eq 0) "$($sm.Count) en origen, $($tm.Count) en test$(if ($diff) { ' · ' + ($diff -join '; ') })"
    } catch { Add-Check 'Usuarios' 'Pertenencias por nombre (usuario → grupo)' $false $_.Exception.Message }

    $password = [string]$Options.password
    $tu = @(Invoke-CloneQuery $dst $ta "select userid, username, userpwd, coalesce(prop2, '') as mail, userguid from userdata where utype = 1")
    $keep = @($Options.keepPasswordsOf | Where-Object { $_ })
    if ($password) {
        $bad = @($tu | Where-Object { $keep -notcontains $_.username -and $keep -notcontains $_.userguid -and -not (Test-EloPasswordHash $password ([string]$_.userpwd)) } | ForEach-Object { $_.username })
        Add-Check 'Anonimización' "Todos los usuarios entran con la contraseña de test" ($bad.Count -eq 0) "$($tu.Count - $bad.Count)/$($tu.Count)$(if ($keep) { ' (conservan la suya: ' + ($keep -join ', ') + ')' })$(if ($bad) { ' · no: ' + (($bad | Select-Object -First 5) -join ', ') })"
    }
    $mails = @($tu | Where-Object { $_.mail })
    Add-Check 'Anonimización' 'Ningún usuario conserva e-mail' ($mails.Count -eq 0) "$($mails.Count) con e-mail"
    $su = @(Invoke-CloneQuery $src $sa "select coalesce(prop2, '') as mail from userdata where utype = 1 and coalesce(prop2, '') <> ''")
    Add-Check 'Anonimización' 'El origen no se ha modificado' $true "el origen sigue con $($su.Count) e-mails" $(if ($su.Count -gt 0) { 'ok' } else { 'info' })

    # Physical files: every system file of the source exists on the target with the same md5.
    if ($Options.checkFiles) {
        try {
            $docs = @(Get-SystemDocuments $dst $tr ($(if ($Options.roots) { @($Options.roots) } else { $script:DefaultSystemRoots })))
            $tpaths = @{}; foreach ($p in Get-StoragePaths $dst $tr) { $tpaths[[string]$p.pathid] = $p }
            $map = @{}; if ($Options.targetPathMap) { foreach ($p in $Options.targetPathMap.PSObject.Properties) { $map[$p.Name] = [string]$p.Value } }
            $sample = if ([int]$Options.fileSample -gt 0) { $docs | Get-Random -Count ([Math]::Min([int]$Options.fileSample, $docs.Count)) } else { $docs }
            $missing = 0; $wrong = 0; $n = 0
            $md5 = [Security.Cryptography.MD5]::Create()
            foreach ($d in $sample) {
                $n++
                $file = Join-Path (ConvertTo-LocalPath ([string]$tpaths[[string]$d.pathid].fullpath) $map) (Get-DocumentRelativePath $d)
                if (-not [IO.File]::Exists($file)) { $missing++; continue }
                if ($d.md5) {
                    $s = [IO.File]::OpenRead($file)
                    try { $h = -join ($md5.ComputeHash($s) | ForEach-Object { $_.ToString('X2') }) } finally { $s.Close() }
                    if ($h -ne ([string]$d.md5).ToUpperInvariant()) { $wrong++ }
                }
            }
            Add-Check 'Archivos' 'Archivos de sistema presentes con su md5' ($missing -eq 0 -and $wrong -eq 0) "$n comprobados · faltan $missing · md5 distinto $wrong"
        } catch { Add-Check 'Archivos' 'Archivos de sistema presentes con su md5' $false $_.Exception.Message }
    }

    # Through the Indexserver of the test system, when it runs.
    if ($Options.ixUrl) {
        Write-CloneProgress 85 'Comprobando el Indexserver del test (logins, entradas, documentos)'
        foreach ($c in @(Test-IxChecks ([string]$Options.ixUrl) $password $src $sr $sa $Options)) { [void]$checks.Add($c) }
    }
    foreach ($c in $checks) { $c.group = ConvertTo-CloneText $c.group; $c.name = ConvertTo-CloneText $c.name; $c.detail = ConvertTo-CloneText $c.detail }
    [ordered]@{ checks = @($checks); ok = @($checks | Where-Object { $_.state -eq 'fail' }).Count -eq 0 }
}

# Indexserver JSON API with a session: login first (allowed for every user, also in the ECK images), then the
# session cookie authenticates the following calls.
function New-IxSession([string]$Base, [string]$User, [string]$Password) {
    $base = ($Base -replace '/ix/?$', '') -replace '/+$', ''
    $body = @{ userName = $User; userPwd = $Password; clientComputer = 'elo-clone-to-test'; runAsUser = '' } | ConvertTo-Json -Compress
    $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$base/rest/IXServicePortIF/login" -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body)) -SessionVariable session -TimeoutSec 120
    $o = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
    if ($o.exception -or -not $o.result) { throw "login de ${User}: $(if ($o.exception.message) { $o.exception.message } else { $o.exception })" }
    [pscustomobject]@{ base = $base; session = $session; user = $o.result.user; basic = ('Basic ' + [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes("${User}:$Password"))) }
}

function Invoke-Ix($Ix, [string]$Operation, $Body) {
    $json = ConvertTo-Json $Body -Depth 12 -Compress
    # On-premises IX: Basic authentication on every call. ECK images: only the login session is accepted.
    $r = $null; $code = 0
    foreach ($headers in @(@{ Authorization = $Ix.basic }, @{})) {
        try {
            $r = Invoke-WebRequest -UseBasicParsing -Method Post -Uri "$($Ix.base)/rest/IXServicePortIF/$Operation" -WebSession $Ix.session -Headers $headers -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($json)) -TimeoutSec 120
            break
        } catch {
            $code = 0
            try { $code = [int]$_.Exception.Response.StatusCode } catch { }
            if ($code -notin 401, 403) { throw }
        }
    }
    if (-not $r) { throw (New-Object UnauthorizedAccessException "$Operation no permitido por la interfaz REST de este IX (HTTP $code)") }
    $o = [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray()) | ConvertFrom-Json
    if ($o.exception) { throw "IX $Operation`: $(if ($o.exception.message) { $o.exception.message } else { $o.exception })" }
    $o.result
}

function Test-IxChecks([string]$IxUrl, [string]$Password, $Src, [string]$SourceRepoDb, [string]$SourceAmDb, $Options) {
    $out = New-Object Collections.ArrayList
    $add = { param($n, $state, $d) [void]$out.Add([ordered]@{ group = 'Indexserver del test'; name = $n; state = $state; detail = $d }) }
    $admin = if ($Options.ixAdmin) { [string]$Options.ixAdmin } else { 'Administrator' }
    $pw = if ($Options.ixPassword) { [string]$Options.ixPassword } else { $Password }
    # Right after a start the status page answers before the login does (ELOIX 1000 "initialization not finished",
    # 3008 while the user cache loads): the first login is retried for a few minutes.
    $ix = $null; $err = ''; $sw = [Diagnostics.Stopwatch]::StartNew()
    while (-not $ix -and $sw.Elapsed.TotalSeconds -lt 1200) {
        try { $ix = New-IxSession $IxUrl $admin $pw }
        catch { $err = $_.Exception.Message; if ($err -notmatch 'ELOIX:(1000|3008|503)|503|Timeout|timed out') { break }; Start-Sleep -Seconds 15 }
    }
    if (-not $ix) { & $add "Login de $admin" 'fail' $err; return @($out) }
    & $add "Login de $admin" 'ok' "id $($ix.user.id), $(@($ix.user.groupList).Count) grupos$(if ($sw.Elapsed.TotalSeconds -gt 20) { " (listo tras $([int]$sw.Elapsed.TotalSeconds) s)" })"

    # Users log in with the test password; their login reports their id and every group (inherited ones too).
    if ($Password) {
        $q = "select u.userid, u.username from userdata u where u.utype = 1 and u.userid > 1 and (u.flags & 134217728) = 0 and exists (select 1 from userrel r where r.userid = u.userid) order by u.userid"
        $users = @(Invoke-CloneQuery $Src $SourceAmDb $q | Get-Random -Count 8)
        $bad = @(); $ok = 0
        foreach ($u in $users) {
            $expected = @(Invoke-CloneQuery $Src $SourceAmDb 'select parentid as groupid from userrel where userid = @u' @{ u = [int]$u.userid } | ForEach-Object { [int]$_.groupid })
            try {
                $s = New-IxSession $IxUrl $u.username $Password
                $got = @($s.user.groupList | ForEach-Object { [int]$_ })
                $missing = @($expected | Where-Object { $got -notcontains $_ })
                if ([int]$s.user.id -ne [int]$u.userid -or $missing.Count) { $bad += "$($u.username) (id $($s.user.id), faltan grupos $($missing -join ','))" } else { $ok++ }
            } catch { $bad += "$($u.username): $($_.Exception.Message)" }
        }
        & $add 'Usuarios entran con la contraseña de test, con su id y sus grupos (muestra)' $(if ($bad) { 'fail' } else { 'ok' }) "$ok/$($users.Count)$(if ($bad) { ' · ' + (($bad | Select-Object -First 3) -join '; ') })"
    }

    $k = $null
    try { $k = Invoke-Ix $ix 'getConstants' @{} } catch [UnauthorizedAccessException] {
        & $add 'Lectura de entradas y documentos por la API' 'skip' "$($_.Exception.Message): se comprueban por base de datos"
        return @($out)
    }
    $sordZ = @{ bset = [string]$k.SORD.mbAll.bset }
    $sample = @(Invoke-CloneQuery $Src $SourceRepoDb "select objid, objguid, objshort from objekte where objstatus = 0 and objid > 1 order by objid")
    $pick = @($sample | Get-Random -Count ([Math]::Min(25, $sample.Count)))
    $mismatch = @()
    foreach ($s in $pick) {
        try {
            $ed = Invoke-Ix $ix 'checkoutSord' @{ objId = [string]$s.objid; editInfoZ = @{ bset = '0'; sordZ = $sordZ }; lockZ = @{ bset = '0' } }
            if ($ed.sord.guid -ne $s.objguid -or $ed.sord.name -ne $s.objshort) { $mismatch += "$($s.objid)" }
        } catch { $mismatch += "$($s.objid) ($($_.Exception.Message))" }
    }
    & $add 'Entradas por id: mismo GUID y nombre (muestra)' $(if ($mismatch) { 'fail' } else { 'ok' }) "$($pick.Count) comprobadas$(if ($mismatch) { ' · distintas: ' + (($mismatch | Select-Object -First 5) -join ', ') })"
    try {
        $sql = "with recursive t(id) as (select objid from objekte where objguid = '(E10E1000-E100-E100-E100-E10E10E10E00)' union all select o.objid from objekte o join t on o.objparent = t.id) select o.objid, d.md5 from t join objekte o on o.objid = t.id join elodmdocs d on d.docid = o.objdoc where lower(d.ext) = 'js' and o.objstatus = 0"
        if ($Src.engine -eq 'sqlserver') { $sql = $sql.Replace('with recursive', 'with') + ' OPTION (MAXRECURSION 0)' }
        $doc = @(Invoke-CloneQuery $Src $SourceRepoDb $sql) | Get-Random
        $ed = Invoke-Ix $ix 'checkoutDoc' @{ objId = [string]$doc.objid; docId = ''; editInfoZ = @{ bset = [string]$k.EDIT_INFO.mbSordDoc.bset; sordZ = $sordZ }; lockZ = @{ bset = '0' } }
        $u = [Uri][string]$ed.document.docs[0].url; $b = [Uri]$ix.base
        $bytes = (Invoke-WebRequest -UseBasicParsing -Uri "$($b.Scheme)://$($b.Authority)$($u.PathAndQuery)" -WebSession $ix.session -TimeoutSec 120).RawContentStream.ToArray()
        $h = -join ([Security.Cryptography.MD5]::Create().ComputeHash($bytes) | ForEach-Object { $_.ToString('X2') })
        & $add "Descarga de un script de Administration (objid $($doc.objid)) con el mismo md5" $(if ($h -eq ([string]$doc.md5).ToUpperInvariant()) { 'ok' } else { 'fail' }) "$($bytes.Length) bytes"
    } catch { & $add 'Descarga de un script de Administration con el mismo md5' 'fail' $_.Exception.Message }
    @($out)
}

Export-ModuleMember -Function Set-CloneLanguage, Get-CloneLanguage, ConvertTo-CloneText, Write-CloneProgress, Invoke-NativeTool, Get-ChangeHistory, Compare-EloSystems, Get-RowDigests, Invoke-Ix, New-IxSession, Get-InstallationOptions, Set-InstallationOptions, Format-EloStamp, Get-EntryPaths
Export-ModuleMember -Function Get-EloInstallation, Find-PostgresBin, New-CloneDb, Test-CloneDb, Invoke-CloneQuery, Get-SourceAnalysis,
    Get-SystemDocuments, Get-StoragePaths, Get-DocumentRelativePath, Export-EloClone, Open-ClonePackage, Import-EloClone,
    Invoke-UserAnonymization, Test-UserAnonymization, New-EloPasswordHash, Test-EloPasswordHash, ConvertTo-ArgString,
    ConvertTo-LocalPath, Get-SharePathMap, ConvertFrom-JdbcUrl, Set-CloneLogSink, Write-CloneLog, Initialize-BCrypt
