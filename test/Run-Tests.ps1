# Offline tests: powershell -NoProfile -ExecutionPolicy Bypass -File test\Run-Tests.ps1
$ErrorActionPreference = 'Stop'
Import-Module (Join-Path $PSScriptRoot '..\lib\EloClone.psm1') -Force
$script:failed = 0; $script:passed = 0
function Check([string]$Name, [scriptblock]$Test) {
    try { $r = & $Test; if ($r -ne $true) { throw "resultado: $r" }; $script:passed++; Write-Host "ok   $Name" }
    catch { $script:failed++; Write-Host "FAIL $Name -> $($_.Exception.Message)" -ForegroundColor Red }
}
function Throws([scriptblock]$Block) { try { & $Block; $false } catch { $true } }

Initialize-BCrypt
Check 'bcrypt: OpenBSD vector U*U' { [EloBCrypt]::Hash('U*U', '$2a$05$CCCCCCCCCCCCCCCCCCCCC.') -eq '$2a$05$CCCCCCCCCCCCCCCCCCCCC.E5YPO9kmyuRGyh0XouQYb4YMJKvyOeW' }
Check 'bcrypt: empty password vector' { [EloBCrypt]::Hash('', '$2a$06$DCq7YPn5Rq63x1Lad4cll.') -eq '$2a$06$DCq7YPn5Rq63x1Lad4cll.TV4S6ytwfsfvkgY8jIucDrjc8deX1s.' }
Check 'bcrypt: new hash verifies and differs by salt' {
    $a = New-EloPasswordHash 'elo'; $b = New-EloPasswordHash 'elo'
    (Test-EloPasswordHash 'elo' $a) -and (Test-EloPasswordHash 'elo' $b) -and $a -ne $b -and -not (Test-EloPasswordHash 'Elo' $a) -and $a.StartsWith('$2a$10$')
}
Check 'bcrypt: malformed hash is rejected, not thrown' { -not (Test-EloPasswordHash 'elo' 'I$O#qY') }

Check 'jdbc: postgresql' { $j = ConvertFrom-JdbcUrl 'jdbc:postgresql://localhost:5432/Repo1'; $j.engine -eq 'postgresql' -and $j.host -eq 'localhost' -and $j.port -eq 5432 -and $j.database -eq 'Repo1' }
Check 'jdbc: postgresql without port' { (ConvertFrom-JdbcUrl 'jdbc:postgresql://db1/eloam').port -eq 5432 }
Check 'jdbc: sqlserver with instance' { $j = ConvertFrom-JdbcUrl 'jdbc:sqlserver://ELOSRV\SQLEXPRESS;databaseName=elo20;encrypt=false'; $j.engine -eq 'sqlserver' -and $j.host -eq 'ELOSRV' -and $j.instance -eq 'SQLEXPRESS' -and $j.database -eq 'elo20' }
Check 'jdbc: sqlserver with port' { $j = ConvertFrom-JdbcUrl 'jdbc:sqlserver://sql.local:1433;database=Archiv'; $j.port -eq 1433 -and $j.database -eq 'Archiv' -and $j.instance -eq '' }
Check 'jdbc: unknown driver fails' { Throws { ConvertFrom-JdbcUrl 'jdbc:oracle:thin:@x:1521:y' } }

Check 'file name: first folder' { (Get-DocumentRelativePath @{ docid = 1; ext = 'BMP'; relfilepath = '' }) -eq 'UPR00000\00000001.bmp' }
Check 'file name: second folder (verified on ELO 25)' { (Get-DocumentRelativePath @{ docid = 4096; ext = 'png'; relfilepath = '' }) -eq 'UPR00001\00001000.png' }
Check 'file name: large id' { (Get-DocumentRelativePath @{ docid = 0x1B0E5; ext = 'pdf'; relfilepath = $null }) -eq 'UPR0001B\0001B0E5.pdf' }
Check 'file name: individual path wins' { (Get-DocumentRelativePath @{ docid = 7; ext = 'pdf'; relfilepath = '\group1\a.pdf' }) -eq 'group1\a.pdf' }

Check 'share map from ELO root' { $m = Get-SharePathMap '\\192.0.2.10\C$\ELO'; $m['C:\'] -eq '\\192.0.2.10\C$\' }
Check 'share map: local root gives none' { (Get-SharePathMap 'C:\ELO').Count -eq 0 }
Check 'path translation' { (ConvertTo-LocalPath 'C:\ELO\archive\R\basis\data' @{ 'C:\' = '\\h\C$\' }) -eq '\\h\C$\ELO\archive\R\basis\data' }
Check 'path translation: other drive untouched' { (ConvertTo-LocalPath 'D:\x' @{ 'C:\' = '\\h\C$\' }) -eq 'D:\x' }

Check 'argument quoting' {
    (ConvertTo-ArgString 'abc') -eq 'abc' -and (ConvertTo-ArgString 'a b') -eq '"a b"' -and
    (ConvertTo-ArgString 'C:\Program Files\x\') -eq '"C:\Program Files\x\\"' -and (ConvertTo-ArgString 'say "hi"') -eq '"say \"hi\""' -and (ConvertTo-ArgString '') -eq '""'
}

Check 'database spec rejects bad engine and host' {
    (Throws { New-CloneDb @{ engine = 'oracle'; host = 'x' } }) -and (Throws { New-CloneDb @{ engine = 'sqlserver'; host = 'x;drop' } })
}

$tmp = Join-Path ([IO.Path]::GetTempPath()) ("eloclone-test-" + [guid]::NewGuid().ToString('N').Substring(0, 6))
try {
    $ix = Join-Path $tmp 'config\ix-Repo1\ELO-X-1'; $am = Join-Path $tmp 'config\am-eloam\ELO-X-1'
    New-Item -ItemType Directory -Force -Path $ix, $am | Out-Null
    $xml = '<?xml version="1.0" encoding="UTF-8"?><!DOCTYPE properties SYSTEM "http://java.sun.com/dtd/properties.dtd"><properties><entry key="dbpwd">1-2-3</entry><entry key="database">{0}</entry><entry key="jdbcurl">jdbc:postgresql://localhost:5432/{0}</entry><entry key="dbuser">elodb</entry></properties>'
    [IO.File]::WriteAllText((Join-Path $ix 'config.xml'), ($xml -f 'Repo1'))
    [IO.File]::WriteAllText((Join-Path $am 'config.xml'), ($xml -f 'eloam_x'))
    Check 'installation detection' {
        $i = Get-EloInstallation $tmp
        $r = @($i.repositories)[0]
        @($i.repositories).Count -eq 1 -and $r.repository -eq 'Repo1' -and $r.repositoryDb -eq 'Repo1' -and $r.accessManagerDb -eq 'eloam_x' -and $r.user -eq 'elodb' -and $r.engine -eq 'postgresql'
    }
    $pkg = Join-Path $tmp 'p.elotest'; New-Item -ItemType Directory -Path $pkg | Out-Null
    [IO.File]::WriteAllText((Join-Path $pkg 'manifest.json'), '{"format":"elo-clone-to-test/1","source":{"engine":"postgresql"}}')
    Check 'package opens by folder and by manifest' { (Open-ClonePackage $pkg).manifest.source.engine -eq 'postgresql' -and (Open-ClonePackage (Join-Path $pkg 'manifest.json')).path -eq $pkg }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    [IO.Compression.ZipFile]::CreateFromDirectory($pkg, "$pkg.zip", [IO.Compression.CompressionLevel]::Fastest, $true)
    Remove-Item -LiteralPath $pkg -Recurse
    Check 'package opens from zip' { (Open-ClonePackage "$pkg.zip").manifest.format -eq 'elo-clone-to-test/1' -and (Test-Path (Join-Path $pkg 'manifest.json')) }
    [IO.File]::WriteAllText((Join-Path $pkg 'manifest.json'), '{"format":"other"}')
    Check 'package with unknown format is refused' { Throws { Open-ClonePackage $pkg } }
} finally { Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue }

Import-Module (Join-Path $PSScriptRoot '..\lib\EloDocker.psm1') -Force
$inst = 'elotestunit' + (Get-Random -Maximum 9999)
$dir = Join-Path $PSScriptRoot "..\runtime\docker\$inst"
try {
    Check 'docker: ELO 23 uses one tag per service' {
        $c = New-EloDockerConfig ([pscustomobject]@{ instance = $inst; version = '23'; repository = 'Repo1'; portOffset = 200 })
        $o = [IO.File]::ReadAllText((Join-Path $dir 'docker-compose.override.yml'))
        $c.env.PORT_SERVER -eq '9290' -and $c.env.PORT_POSTGRES -eq '5632' -and $o -match 'server:v23-0\.34' -and $o -match 'tr2:v23-0\.30' -and $o -match 'search:v23-0\.22' -and $o -match '127\.0\.0\.1:5632:5432'
    }
    Check 'docker: secrets are kept on a second run, bcrypt matches the service password' {
        $a = New-EloDockerConfig ([pscustomobject]@{ instance = $inst; version = '25'; repository = 'Repo1'; portOffset = 0 })
        $b = New-EloDockerConfig ([pscustomobject]@{ instance = $inst; version = '25'; repository = 'Repo1'; portOffset = 0 })
        $hash = $a.env.AUTH_SERVICE_PASSWORD_BCRYPT.Replace('$$', '$') -replace '^\$2y\$', '$2a$'
        $a.env.DATABASE_PASSWORD -eq $b.env.DATABASE_PASSWORD -and $a.env.AUTH_SERVICE_PASSWORD -eq $b.env.AUTH_SERVICE_PASSWORD -and (Test-EloPasswordHash $a.env.AUTH_SERVICE_PASSWORD $hash)
    }
    Check 'docker: bad names and versions are refused' {
        (Throws { New-EloDockerConfig ([pscustomobject]@{ instance = 'prod'; version = '25'; repository = 'R' }) }) -and
        (Throws { New-EloDockerConfig ([pscustomobject]@{ instance = $inst; version = '19'; repository = 'R' }) }) -and
        (Throws { New-EloDockerConfig ([pscustomobject]@{ instance = $inst; version = '25'; repository = 'a b' }) })
    }
} finally { Remove-Item -LiteralPath $dir -Recurse -Force -ErrorAction SilentlyContinue }

Write-Host "`n$script:passed ok, $script:failed fallidas"
if ($script:failed) { exit 1 }
