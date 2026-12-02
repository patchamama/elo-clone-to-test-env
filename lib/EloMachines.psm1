# Systems with ELO that can be the source or the target: this computer, Hyper-V and VirtualBox machines, ELO
# instances in Docker (this app's and others, e.g. elo-stack-installer) and remote servers by name or address.
# A system is started here if needed and "resolved" into what the export/import needs: the ELO folder (through
# the administrative share for a Windows machine), the Indexserver URL and the database connection.
$ErrorActionPreference = 'Stop'

function Find-VBoxManage {
    foreach ($p in @("$env:ProgramFiles\Oracle\VirtualBox\VBoxManage.exe", "${env:ProgramFiles(x86)}\Oracle\VirtualBox\VBoxManage.exe")) {
        if ($p -and (Test-Path -LiteralPath $p)) { return $p }
    }
    $c = Get-Command VBoxManage.exe -ErrorAction SilentlyContinue
    if ($c) { $c.Source } else { '' }
}

function Assert-MachineName([string]$Name) {
    if ($Name -notmatch '^[\p{L}\p{N} _.()\-]{1,100}$') { throw "Nombre de máquina no válido: '$Name'" }
    $Name
}

function Find-LocalEloRoot {
    foreach ($d in Get-PSDrive -PSProvider FileSystem -ErrorAction SilentlyContinue) {
        $root = Join-Path $d.Root 'ELO'
        if (Test-Path -LiteralPath (Join-Path $root 'config')) { return $root }
    }
    ''
}

function Get-HyperVMachines {
    try {
        @(Get-VM -ErrorAction Stop | ForEach-Object {
            $ips = @(($_ | Get-VMNetworkAdapter).IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' -and $_ -notlike '169.254.*' })
            [ordered]@{ id = "hyperv:$($_.Name)"; type = 'hyperv'; name = $_.Name; state = [string]$_.State; ip = ($ips | Select-Object -First 1)
                memoryGB = [math]::Round($_.MemoryAssigned / 1GB, 1); canStart = ([string]$_.State -ne 'Running'); canStop = ([string]$_.State -eq 'Running') }
        })
    } catch {
        @([ordered]@{ id = 'hyperv:-'; type = 'hyperv'; name = ''; state = 'unavailable'
            note = 'Hyper-V no está disponible para este usuario: ejecuta la app como administrador o añade el usuario al grupo "Hyper-V-Administratoren / Hyper-V Administrators". Mientras tanto puedes usar la máquina por su nombre o IP (servidor remoto).' })
    }
}

function Get-VirtualBoxMachines {
    $vbox = Find-VBoxManage
    if (-not $vbox) { return @() }
    $running = @((& $vbox list runningvms 2>$null) | ForEach-Object { if ($_ -match '^"(.+)" \{') { $Matches[1] } })
    @((& $vbox list vms 2>$null) | ForEach-Object {
        if ($_ -notmatch '^"(.+)" \{(.+)\}$') { return }
        $name = $Matches[1]; $on = $running -contains $name; $ip = ''
        if ($on) {
            $v = (& $vbox guestproperty get $name '/VirtualBox/GuestInfo/Net/0/V4/IP' 2>$null) -join ''
            if ($v -match 'Value:\s*(\d+\.\d+\.\d+\.\d+)') { $ip = $Matches[1] }
        }
        [ordered]@{ id = "virtualbox:$name"; type = 'virtualbox'; name = $name; state = $(if ($on) { 'Running' } else { 'Off' }); ip = $ip; canStart = (-not $on); canStop = $on }
    })
}

# ELO stacks in Docker: one per compose project that has an ECK "server" container.
function Get-DockerEloMachines {
    $r = Invoke-Docker @('ps', '-a', '--filter', 'label=com.docker.compose.project', '--format', '{{.Label "com.docker.compose.project"}}|{{.Names}}|{{.Image}}|{{.State}}|{{.Ports}}') -AllowFailure
    if ($r.ExitCode -ne 0) { return @() }
    $rows = @(($r.Out -split "`r?`n") | Where-Object { $_ } | ForEach-Object { $p = $_ -split '\|'; [pscustomobject]@{ project = $p[0]; name = $p[1]; image = $p[2]; state = $p[3]; ports = $p[4] } })
    $own = @(Get-EloDockerInstances | ForEach-Object { $_.instance })
    @($rows | Where-Object { $_.image -match 'eck-services/server:' } | ForEach-Object {
        $server = $_
        $all = @($rows | Where-Object { $_.project -eq $server.project })
        $tag = ($server.image -split ':')[-1]
        [ordered]@{ id = "docker:$($server.project)"; type = 'docker'; name = $server.project; state = $(if ($server.state -eq 'running') { 'Running' } else { 'Off' })
            version = $tag; own = ($own -contains $server.project); container = $server.name
            containers = "$(@($all | Where-Object { $_.state -eq 'running' }).Count)/$($all.Count)"
            canStart = ($server.state -ne 'running'); canStop = ($server.state -eq 'running') }
    })
}

function Get-EloMachines {
    $list = @()
    $local = Find-LocalEloRoot
    $list += [ordered]@{ id = 'local'; type = 'local'; name = $env:COMPUTERNAME; state = 'Running'; eloRoot = $local; canStart = $false; canStop = $false
        note = $(if ($local) { '' } else { 'No hay ELO instalado en este equipo (no se encontró \ELO\config)' }) }
    $list += @(Get-HyperVMachines)
    $list += @(Get-VirtualBoxMachines)
    $list += @(Get-DockerEloMachines)
    [ordered]@{ machines = $list; virtualBox = [bool](Find-VBoxManage) }
}

function Set-EloMachineState([string]$Type, [string]$Name, [string]$Action) {
    if ($Action -notin 'start', 'stop') { throw "Acción no válida: $Action" }
    switch ($Type) {
        'hyperv' {
            $vm = Get-VM -Name (Assert-MachineName $Name) -ErrorAction Stop
            if ($Action -eq 'start') { Start-VM -VM $vm } else { Stop-VM -VM $vm -Confirm:$false }
        }
        'virtualbox' {
            $vbox = Find-VBoxManage
            if (-not $vbox) { throw 'VirtualBox no está instalado' }
            $n = Assert-MachineName $Name
            $out = if ($Action -eq 'start') { & $vbox startvm $n --type headless 2>&1 } else { & $vbox controlvm $n acpipowerbutton 2>&1 }
            if ($LASTEXITCODE -ne 0) { throw "VBoxManage: $($out -join ' ')" }
        }
        'docker' {
            if ($Name -notmatch '^[a-z0-9][a-z0-9_-]{0,60}$') { throw "Proyecto de Docker no válido: '$Name'" }
            $ids = @(((Invoke-Docker @('ps', '-aq', '--filter', "label=com.docker.compose.project=$Name")).Out -split "`r?`n") | Where-Object { $_ })
            if (-not $ids.Count) { throw "No hay contenedores del proyecto '$Name'" }
            Invoke-Docker (@($Action) + $ids) | Out-Null
        }
        default { throw "Este sistema no se puede arrancar ni parar desde aquí: $Type" }
    }
}

# Opens the administrative share of a Windows machine with the given account (an open session is reused).
function Connect-AdminShare([string]$Server, [string]$Drive, $Credential) {
    $unc = "\\$Server\$Drive`$"
    if (Test-Path -LiteralPath $unc) { return $unc }
    if ($Credential -and $Credential.user) {
        $user = [string]$Credential.user
        if ($user -notmatch '\\|@') { $user = "$Server\$user" }
        $secure = ConvertTo-SecureString ([string]$Credential.password) -AsPlainText -Force
        $cred = New-Object Management.Automation.PSCredential($user, $secure)
        $name = 'EloShare' + [guid]::NewGuid().ToString('N').Substring(0, 6)
        try { New-PSDrive -Name $name -PSProvider FileSystem -Root $unc -Credential $cred -Scope Global -ErrorAction Stop | Out-Null }
        catch { if ($_.Exception.Message -notmatch '1219|mehrfache|multiple connections') { throw "No se pudo abrir $unc con $user`: $($_.Exception.Message)" } }
    }
    if (-not (Test-Path -LiteralPath $unc)) { throw "No se puede acceder a $unc (indica usuario y contraseña de Windows de esa máquina)" }
    $unc
}

# Tomcat ports of the ELO Application Server that hosts the Indexserver of a repository (webapps\ix-<repository>).
function Get-EloHttpPorts([string]$EloRoot, [string]$Repository = '') {
    $ports = @()
    $servers = @(Get-ChildItem -LiteralPath (Join-Path $EloRoot 'servers') -Directory -ErrorAction SilentlyContinue)
    if ($Repository) {
        $withIx = @($servers | Where-Object { (Test-Path -LiteralPath (Join-Path $_.FullName "webapps\ix-$Repository")) -or (Test-Path -LiteralPath (Join-Path $_.FullName "conf\Catalina\localhost\ix-$Repository.xml")) })
        if ($withIx.Count) { $servers = $withIx }
    }
    foreach ($xml in $servers | ForEach-Object { Join-Path $_.FullName 'conf\server.xml' } | Where-Object { Test-Path -LiteralPath $_ }) {
        foreach ($m in [regex]::Matches([IO.File]::ReadAllText($xml), '<Connector[^>]*\bport="(\d+)"[^>]*>')) {
            $ports += [ordered]@{ port = [int]$m.Groups[1].Value; ssl = ($m.Value -match 'SSLEnabled="true"|scheme="https"') }
        }
    }
    # One entry per port; plain HTTP first, ELO's default 9090 first of all.
    @($ports | Group-Object { $_.port } | ForEach-Object { $_.Group[0] } | Sort-Object @{ Expression = { $_.ssl } }, @{ Expression = { $_.port -ne 9090 } }, @{ Expression = { $_.port } })
}

function Test-IxUrl([string]$Url) {
    try {
        $r = Invoke-WebRequest -UseBasicParsing -Uri "$Url`?cmd=status" -TimeoutSec 10
        $r.StatusCode -eq 200
    } catch { $false }
}

# What the export or import needs to work with one system.
function Resolve-EloMachine($Request) {
    $type = [string]$Request.type; $name = [string]$Request.name
    $result = [ordered]@{ type = $type; name = $name; eloRoot = ''; host = ''; repositories = @(); ixUrl = ''; db = $null; container = ''; instance = ''; pathMap = @{}; notes = @() }
    if ($type -eq 'docker') {
        $own = @(Get-EloDockerInstances | Where-Object { $_.instance -eq $name })
        if ($own.Count) {
            $i = $own[0]
            $result.instance = $name; $result.container = $i.target.container; $result.ixUrl = $i.links.ix
            $result.db = [ordered]@{ engine = 'postgresql'; host = '127.0.0.1'; port = $i.target.port; user = $i.target.user; password = (Get-EloDockerSecret $name 'DATABASE_PASSWORD'); container = "$name-postgres" }
            $result.repositories = @([ordered]@{ repository = $i.repository; repositoryDb = $i.repository; accessManagerDb = 'eloam'; engine = 'postgresql' })
            return $result
        }
        # A stack of another tool: its database is reachable only if its PostgreSQL publishes a port.
        $server = (Invoke-Docker @('ps', '-a', '--filter', "label=com.docker.compose.project=$name", '--format', '{{.Names}}|{{.Image}}|{{.Ports}}')).Out -split "`r?`n" | Where-Object { $_ }
        $srv = $server | Where-Object { $_ -match 'eck-services/server:' } | Select-Object -First 1
        $pg = $server | Where-Object { $_ -match 'postgres' } | Select-Object -First 1
        if ($srv) {
            $result.container = ($srv -split '\|')[0]
            if (($srv -split '\|')[2] -match '(\d+)->9090') { $result.ixUrl = "http://localhost:$($Matches[1])/" }
        }
        if ($pg) {
            $port = if (($pg -split '\|')[2] -match '(\d+)->5432') { [int]$Matches[1] } else { 5432 }
            $result.db = [ordered]@{ engine = 'postgresql'; host = '127.0.0.1'; port = $port; user = 'elodb'; password = ''; container = ($pg -split '\|')[0] }
            $result.notes += 'Escribe la contraseña de la base de datos (DATABASE_PASSWORD del .env de esa instalación).'
        } else { $result.notes += 'No se encontró el contenedor de PostgreSQL de esta pila.' }
        return $result
    }
    if ($type -eq 'local') {
        $result.host = 'localhost'; $result.eloRoot = $(if ($Request.eloRoot) { [string]$Request.eloRoot } else { Find-LocalEloRoot })
    } else {
        $result.host = $(if ($Request.host) { [string]$Request.host } elseif ($Request.ip) { [string]$Request.ip } else { '' })
        if (-not $result.host -and $type -eq 'hyperv') { $result.host = @((Get-VM -Name $name | Get-VMNetworkAdapter).IPAddresses | Where-Object { $_ -match '^\d+\.\d+\.\d+\.\d+$' })[0] }
        if (-not $result.host -and $type -eq 'virtualbox') { $result.host = (@(Get-VirtualBoxMachines) | Where-Object { $_.name -eq $name } | Select-Object -First 1).ip }
        if (-not $result.host) { throw 'No se conoce la dirección de la máquina: arráncala o indica su nombre o IP' }
        if ($result.host -notmatch '^[\p{L}\p{N}.\-]{1,200}$') { throw "Servidor no válido: $($result.host)" }
        foreach ($drive in 'C', 'D', 'E') {
            try {
                $share = Connect-AdminShare $result.host $drive $Request.credential
                if (Test-Path -LiteralPath "$share\ELO\config") { $result.eloRoot = "$share\ELO"; break }
            } catch { if ($drive -eq 'C') { $result.notes += $_.Exception.Message } }
        }
    }
    if (-not $result.eloRoot) { $result.notes += 'No se encontró la carpeta de ELO (\ELO\config): indícala a mano.'; return $result }
    $inst = Get-EloInstallation $result.eloRoot
    $result.pathMap = $inst.pathMap
    $result.repositories = @($inst.repositories)
    $repo = @($inst.repositories)[0]
    if ($repo) {
        $dbHost = if ($repo.host -in 'localhost', '127.0.0.1', '.') { $(if ($type -eq 'local') { 'localhost' } else { $result.host }) } else { $repo.host }
        $result.db = [ordered]@{ engine = $repo.engine; host = $dbHost; port = $repo.port; instance = $repo.sqlInstance; user = $repo.user; password = ''; postgresBin = $inst.postgresBin }
        $ixHost = if ($type -eq 'local') { 'localhost' } else { $result.host }
        foreach ($p in Get-EloHttpPorts $result.eloRoot $repo.repository) {
            $url = "$(if ($p.ssl) { 'https' } else { 'http' })://${ixHost}:$($p.port)/ix-$($repo.repository)/ix"
            if (-not $p.ssl -and (Test-IxUrl $url)) { $result.ixUrl = $url; break }
            if (-not $result.ixUrl) { $result.ixUrl = $url }
        }
    }
    $result
}

Export-ModuleMember -Function Get-EloMachines, Set-EloMachineState, Resolve-EloMachine, Find-VBoxManage, Get-EloHttpPorts
