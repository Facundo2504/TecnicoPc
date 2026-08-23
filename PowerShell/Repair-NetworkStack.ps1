#requires -version 5.1

<#
.SYNOPSIS
    Diagnostica y repara problemas de red de Windows con una estrategia escalonada.

.DESCRIPTION
    Crea una evidencia completa por ejecucion, diagnostica por capas y aplica solamente
    las remediaciones justificadas por el diagnostico. No cambia DNS, proxy, firewall,
    MTU, offloads ni parametros de "optimizacion" TCP.

    Modos:
      -DiagnoseOnly    Solo evidencia y diagnostico. No requiere elevacion.
      -Repair          Reparacion interactiva: conservadora primero; acciones
                       disruptivas solo con seleccion y confirmacion explicitas.
      -NonInteractive Reparaciones conservadoras solamente. Nunca reinicia adaptadores
                       ni restablece Winsock/TCP-IP.

    -InterfaceAlias permite acotar por coincidencia exacta las capas locales. Las
    pruebas DNS/TCP/HTTPS siguen siendo globales en Windows PowerShell 5.1 y el reporte
    las marca como no vinculadas a una interfaz concreta.

    Codigos de salida:
       0 Red operativa sin degradacion detectada.
      10 Red operativa con indicios medidos de degradacion.
      20 Problema de conectividad no resuelto o detectado en DiagnoseOnly.
      21 Se necesita elevacion para la reparacion solicitada.
      22 El usuario declino explicitamente la remediacion disruptiva restante.
      23 Una accion (DHCP/Winsock/TCP-IP) informo exito con reinicio requerido.
      30 Error interno o parametros de prueba no validos.

.NOTES
    Compatible con Windows PowerShell 5.1 y Windows 10/11. Sin dependencias externas.
    Un resultado saludable no garantiza que servicios de terceros, la LAN o el ISP
    permanezcan disponibles; el reporte conserva la evidencia observada en ese momento.
#>

[CmdletBinding()]
param(
    [switch]$DiagnoseOnly,
    [switch]$Repair,
    [switch]$NonInteractive,

    # Alcance exacto para las capas locales. No se aceptan comodines.
    [string]$InterfaceAlias,

    [string[]]$IpTargets = @('1.1.1.1', '8.8.8.8'),
    [string[]]$DnsTargets = @('www.microsoft.com', 'example.com'),
    [string[]]$HttpsTargets = @('https://www.microsoft.com/', 'https://example.com/'),

    # Se validan manualmente dentro del flujo para que la invocacion directa
    # tambien normalice parametros invalidos al codigo 30.
    [object]$IcmpSamples = 6,

    [object]$TcpTimeoutMs = 3500,

    # El BAT usa este switch solamente para controlar su pausa; no cambia el diagnostico.
    [switch]$NoPause
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$script:SessionPath = $null
$script:LogFile = $null
$script:Actions = New-Object System.Collections.ArrayList
$script:DiagnosisSequence = 0
$script:RequiresRestart = $false
$script:RestartReasons = New-Object System.Collections.ArrayList
$script:AdapterSelectionDeclined = $false
$script:StartedAt = Get-Date

function ConvertTo-ValidatedInteger {
    param(
        [Parameter(Mandatory = $true)]$Value,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][int]$Minimum,
        [Parameter(Mandatory = $true)][int]$Maximum
    )
    $parsed = 0
    if (-not [int]::TryParse([string]$Value, [ref]$parsed) -or $parsed -lt $Minimum -or $parsed -gt $Maximum) {
        throw ("{0} debe ser un entero entre {1} y {2}." -f $Name, $Minimum, $Maximum)
    }
    return $parsed
}

function Get-SystemToolPath {
    param([Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9_.-]+\.exe$')][string]$Name)
    # Environment.SystemDirectory proviene del SO; no se usa SystemRoot/PATH
    # heredado para resolver binarios que pueden ejecutarse con elevacion.
    $systemDirectory = [Environment]::SystemDirectory
    if ([string]::IsNullOrWhiteSpace($systemDirectory) -or
        -not (Test-Path -LiteralPath $systemDirectory -PathType Container)) {
        throw 'Windows no devolvio un directorio System32 canonico y accesible.'
    }
    $path = Join-Path ([IO.Path]::GetFullPath($systemDirectory).TrimEnd('\')) $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ("No se encontro la herramienta de Windows: {0}" -f $path)
    }
    return $path
}

function Get-PropertyValue {
    param(
        [AllowNull()]$InputObject,
        [Parameter(Mandatory = $true)][string]$Name,
        [AllowNull()]$Default = $null
    )

    if ($null -eq $InputObject) { return $Default }
    $property = $InputObject.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) { return $Default }
    return $property.Value
}

function Write-Log {
    param(
        [Parameter(Mandatory = $true)][string]$Message,
        [ValidateSet('INFO', 'WARN', 'ERROR', 'ACTION', 'RESULT')]
        [string]$Level = 'INFO',
        [ConsoleColor]$Color = [ConsoleColor]::Gray
    )

    $line = '[{0}] [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    if ($script:LogFile) {
        try { Add-Content -LiteralPath $script:LogFile -Value $line -Encoding UTF8 -ErrorAction Stop } catch { }
    }
    Write-Host $line -ForegroundColor $Color
}

function Write-JsonFile {
    param(
        [Parameter(Mandatory = $true)]$Value,
        [Parameter(Mandatory = $true)][string]$Path,
        [int]$Depth = 10
    )

    $json = $Value | ConvertTo-Json -Depth $Depth
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Add-ActionRecord {
    param(
        [Parameter(Mandatory = $true)][string]$Stage,
        [Parameter(Mandatory = $true)][string]$Action,
        [Parameter(Mandatory = $true)][string]$Status,
        [string]$Detail = ''
    )

    [void]$script:Actions.Add([pscustomobject][ordered]@{
        Timestamp = (Get-Date).ToString('o')
        Stage     = $Stage
        Action    = $Action
        Status    = $Status
        Detail    = $Detail
    })
}

function New-NetworkSessionDirectory {
    $projectRoot = Split-Path -Parent $PSScriptRoot
    $logRoot = Join-Path $projectRoot 'logs'
    [void](New-Item -ItemType Directory -Path $logRoot -Force)

    $stem = 'network-{0}-{1}' -f (Get-Date -Format 'yyyyMMdd-HHmmss'), $PID
    for ($suffix = 0; $suffix -lt 100; $suffix++) {
        $name = if ($suffix -eq 0) { $stem } else { '{0}_{1}' -f $stem, $suffix }
        $candidate = Join-Path $logRoot $name
        if (-not (Test-Path -LiteralPath $candidate)) {
            [void](New-Item -ItemType Directory -Path $candidate -ErrorAction Stop)
            return $candidate
        }
    }

    throw 'No se pudo reservar una carpeta unica para la sesion de red.'
}

function Test-IsAdministrator {
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function Assert-TestTargets {
    if (@($IpTargets).Count -eq 0 -or @($DnsTargets).Count -eq 0 -or @($HttpsTargets).Count -eq 0) {
        throw 'IpTargets, DnsTargets y HttpsTargets requieren al menos un valor cada uno.'
    }
    for ($index = 0; $index -lt $IpTargets.Count; $index++) {
        $target = $IpTargets[$index]
        $address = $null
        if (-not [Net.IPAddress]::TryParse($target, [ref]$address) -or
            $address.AddressFamily -ne [Net.Sockets.AddressFamily]::InterNetwork) {
            throw ("Target IP #{0} invalido; se exige una direccion IPv4 literal." -f ($index + 1))
        }
    }

    for ($index = 0; $index -lt $DnsTargets.Count; $index++) {
        $target = $DnsTargets[$index]
        if ([string]::IsNullOrWhiteSpace($target) -or
            [Uri]::CheckHostName($target) -ne [UriHostNameType]::Dns) {
            throw ("Target DNS #{0} invalido." -f ($index + 1))
        }
    }

    for ($index = 0; $index -lt $HttpsTargets.Count; $index++) {
        $target = $HttpsTargets[$index]
        $uri = $null
        if (-not [Uri]::TryCreate($target, [UriKind]::Absolute, [ref]$uri) -or
            $uri.Scheme -ne 'https' -or
            [string]::IsNullOrWhiteSpace($uri.Host) -or
            -not [string]::IsNullOrWhiteSpace($uri.UserInfo) -or
            -not [string]::IsNullOrWhiteSpace($uri.Query) -or
            -not [string]::IsNullOrWhiteSpace($uri.Fragment)) {
            throw ("Target HTTPS #{0} invalido; se exige https sin credenciales, query ni fragmento." -f ($index + 1))
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($InterfaceAlias) -and
        ($InterfaceAlias.IndexOfAny([char[]]@("`r", "`n", [char]0)) -ge 0 -or $InterfaceAlias.IndexOf('*') -ge 0 -or $InterfaceAlias.IndexOf('?') -ge 0)) {
        throw 'InterfaceAlias debe ser un alias exacto, sin comodines ni caracteres de control.'
    }
}

function Get-RedactedUriDescriptor {
    param([AllowNull()][string]$Address)

    if ([string]::IsNullOrWhiteSpace($Address)) {
        return [pscustomobject][ordered]@{
            Configured = $false
            Scheme     = $null
            Host       = $null
            Port       = $null
            Redacted   = '[not-configured]'
        }
    }

    $uri = $null
    if (-not [Uri]::TryCreate($Address, [UriKind]::Absolute, [ref]$uri) -or
        [string]::IsNullOrWhiteSpace($uri.Host)) {
        return [pscustomobject][ordered]@{
            Configured = $true
            Scheme     = $null
            Host       = $null
            Port       = $null
            Redacted   = '[configured-unparseable]'
        }
    }

    $hostForDisplay = $uri.DnsSafeHost
    if ($uri.HostNameType -eq [UriHostNameType]::IPv6) { $hostForDisplay = '[{0}]' -f $hostForDisplay }
    return [pscustomobject][ordered]@{
        Configured = $true
        Scheme     = $uri.Scheme.ToLowerInvariant()
        Host       = $uri.DnsSafeHost
        Port       = [int]$uri.Port
        Redacted   = '{0}://{1}:{2}/[redacted]' -f $uri.Scheme.ToLowerInvariant(), $hostForDisplay, $uri.Port
    }
}

function Get-RedactedProxySummary {
    param([AllowNull()][string]$RawValue)

    if ([string]::IsNullOrWhiteSpace($RawValue)) {
        return [pscustomobject][ordered]@{
            Configured         = $false
            RawValuePresent    = $false
            Endpoints          = @()
            UnparsedEntryCount = 0
            Redacted           = '[not-configured]'
        }
    }

    $endpoints = New-Object System.Collections.ArrayList
    $unparsed = 0
    $tokens = @($RawValue -split '[;,\s]+' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) })
    foreach ($rawToken in $tokens) {
        $token = $rawToken.Trim().Trim(',')
        $schemeHint = 'http'
        if ($token -match '^(?<scheme>https?|socks)=(?<endpoint>.+)$') {
            $schemeHint = $Matches.scheme
            $token = $Matches.endpoint
        }
        if ($token -notmatch '://' -and $token -notmatch ':\d{1,5}$') {
            continue
        }
        $candidate = if ($token -match '://') { $token } else { '{0}://{1}' -f $schemeHint, $token }
        $descriptor = Get-RedactedUriDescriptor -Address $candidate
        if ($descriptor.Host) {
            [void]$endpoints.Add($descriptor)
        }
        else {
            $unparsed++
        }
    }

    $uniqueEndpoints = @($endpoints | Group-Object Scheme, Host, Port | ForEach-Object { $_.Group[0] })
    return [pscustomobject][ordered]@{
        Configured         = $(if ($uniqueEndpoints.Count -gt 0) { $true } else { $null })
        RawValuePresent    = $true
        Endpoints          = @($uniqueEndpoints)
        UnparsedEntryCount = $unparsed
        Redacted           = $(if ($uniqueEndpoints.Count -gt 0) { ($uniqueEndpoints.Redacted -join '; ') } else { '[configured-or-direct; raw-value-not-persisted]' })
    }
}

function Get-RedactedListPresence {
    param([AllowNull()][string]$RawValue)
    $configured = -not [string]::IsNullOrWhiteSpace($RawValue)
    $count = if ($configured) { @($RawValue -split '[;,]' | Where-Object { -not [string]::IsNullOrWhiteSpace($_) }).Count } else { 0 }
    return [pscustomobject][ordered]@{
        Configured = $configured
        EntryCount = $count
        Redacted   = $(if ($configured) { '[configured-redacted]' } else { '[not-configured]' })
    }
}

function Get-SanitizedErrorText {
    param([AllowNull()][string]$Message)
    if ([string]::IsNullOrWhiteSpace($Message)) { return '' }
    # Ultima barrera para failure/session.log: nunca persistir paths, queries o
    # credenciales embebidas en una URI que aparezca en una excepcion inesperada.
    return [regex]::Replace($Message, '(?i)\b[a-z][a-z0-9+.-]*://[^\s"''<>]+', '[uri-redacted]')
}

function Invoke-OptionalQuery {
    param(
        [Parameter(Mandatory = $true)][string]$Label,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock
    )

    try {
        return @(& $ScriptBlock)
    }
    catch {
        Write-Log -Level WARN -Color Yellow -Message ("No se pudo obtener {0}: {1}" -f $Label, $_.Exception.Message)
        return @()
    }
}

function Get-RemoteSessionEvidence {
    $evidence = New-Object System.Collections.ArrayList

    if ($env:SESSIONNAME -like 'RDP-*') {
        [void]$evidence.Add([pscustomobject]@{
            Type   = 'CurrentRdpSession'
            Detail = $env:SESSIONNAME
        })
    }

    try {
        $remotePorts = @(22, 3389, 5985, 5986)
        $connections = @(Get-NetTCPConnection -State Established -ErrorAction Stop |
            Where-Object { $remotePorts -contains $_.LocalPort })
        foreach ($connection in $connections) {
            [void]$evidence.Add([pscustomobject]@{
                Type          = 'EstablishedManagementConnection'
                LocalAddress  = [string]$connection.LocalAddress
                LocalPort     = [int]$connection.LocalPort
                RemoteAddress = [string]$connection.RemoteAddress
                RemotePort    = [int]$connection.RemotePort
                OwningProcess = [int]$connection.OwningProcess
            })
        }
    }
    catch {
        [void]$evidence.Add([pscustomobject]@{
            Type   = 'DetectionUnavailable'
            Detail = $_.Exception.Message
        })
    }

    return @($evidence)
}

function Get-InterfaceFacts {
    $adapters = Invoke-OptionalQuery 'adaptadores' { Get-NetAdapter -ErrorAction Stop }
    $ipInterfaces = Invoke-OptionalQuery 'interfaces IPv4' { Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop }
    $addresses = Invoke-OptionalQuery 'direcciones IPv4' { Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop }
    $routes = Invoke-OptionalQuery 'rutas por defecto' {
        Get-NetRoute -AddressFamily IPv4 -DestinationPrefix '0.0.0.0/0' -ErrorAction Stop |
            Where-Object { [string]$_.State -ne 'Invalid' }
    }
    $dnsServers = Invoke-OptionalQuery 'servidores DNS' { Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop }

    $adapterByIndex = @{}
    foreach ($adapter in $adapters) {
        $index = [int](Get-PropertyValue $adapter 'ifIndex' -Default -1)
        if ($index -ge 0) { $adapterByIndex[$index] = $adapter }
    }

    $facts = New-Object System.Collections.ArrayList
    foreach ($ipInterface in $ipInterfaces) {
        $index = [int](Get-PropertyValue $ipInterface 'InterfaceIndex' -Default -1)
        if ($index -lt 0) { continue }

        $alias = [string](Get-PropertyValue $ipInterface 'InterfaceAlias' -Default '')
        if ($index -eq 1 -or $alias -match '(?i)Loopback|Bucle') { continue }

        $adapter = $null
        if ($adapterByIndex.ContainsKey($index)) { $adapter = $adapterByIndex[$index] }
        $interfaceAddresses = @($addresses | Where-Object { [int]$_.InterfaceIndex -eq $index })
        $validAddresses = @($interfaceAddresses | Where-Object {
            $_.IPAddress -and
            $_.IPAddress -notlike '169.254.*' -and
            $_.IPAddress -notlike '127.*' -and
            $_.IPAddress -ne '0.0.0.0' -and
            ([string](Get-PropertyValue $_ 'AddressState' -Default 'Preferred')) -notin @('Invalid', 'Duplicate', 'Tentative')
        })
        $apipaAddresses = @($interfaceAddresses | Where-Object { $_.IPAddress -like '169.254.*' })
        $interfaceRoutes = @($routes | Where-Object { [int]$_.InterfaceIndex -eq $index })
        $interfaceDns = @($dnsServers | Where-Object { [int]$_.InterfaceIndex -eq $index })
        $serverAddresses = @()
        foreach ($dnsEntry in $interfaceDns) {
            $serverAddresses += @((Get-PropertyValue $dnsEntry 'ServerAddresses' -Default @()))
        }

        $connectionState = [string](Get-PropertyValue $ipInterface 'ConnectionState' -Default 'Unknown')
        $adapterStatus = [string](Get-PropertyValue $adapter 'Status' -Default 'Unknown')
        $isUp = ($connectionState -eq 'Connected' -or $adapterStatus -eq 'Up')

        [void]$facts.Add([pscustomobject][ordered]@{
            InterfaceIndex    = $index
            InterfaceAlias    = $alias
            InterfaceGuid     = [string](Get-PropertyValue $adapter 'InterfaceGuid' -Default '')
            Description       = [string](Get-PropertyValue $adapter 'InterfaceDescription' -Default '')
            Status            = $adapterStatus
            ConnectionState   = $connectionState
            HardwareInterface = [bool](Get-PropertyValue $adapter 'HardwareInterface' -Default $false)
            MacAddress        = [string](Get-PropertyValue $adapter 'MacAddress' -Default '')
            LinkSpeed         = [string](Get-PropertyValue $adapter 'LinkSpeed' -Default '')
            DhcpEnabled       = ([string](Get-PropertyValue $ipInterface 'Dhcp' -Default 'Disabled') -eq 'Enabled')
            IsUp              = $isUp
            HasValidIPv4      = ($validAddresses.Count -gt 0)
            HasApipa          = ($apipaAddresses.Count -gt 0)
            IPv4Addresses     = @($interfaceAddresses | ForEach-Object { [string]$_.IPAddress })
            IPv4Configurations = @($interfaceAddresses | ForEach-Object {
                [pscustomobject]@{
                    IPAddress    = [string]$_.IPAddress
                    PrefixLength = Get-PropertyValue $_ 'PrefixLength'
                    AddressState = [string](Get-PropertyValue $_ 'AddressState' -Default 'Unknown')
                    PrefixOrigin = [string](Get-PropertyValue $_ 'PrefixOrigin' -Default 'Unknown')
                }
            })
            Gateways          = @($interfaceRoutes | Where-Object { [string]$_.NextHop -and [string]$_.NextHop -ne '0.0.0.0' } | ForEach-Object { [string]$_.NextHop } | Select-Object -Unique)
            HasDefaultRoute   = ($interfaceRoutes.Count -gt 0)
            HasOnLinkDefaultRoute = (@($interfaceRoutes | Where-Object { [string]$_.NextHop -eq '0.0.0.0' }).Count -gt 0)
            DnsServers        = @($serverAddresses | Where-Object { $_ } | Select-Object -Unique)
            InterfaceMetric   = Get-PropertyValue $ipInterface 'InterfaceMetric'
        })
    }

    return @($facts)
}

function Get-Ipv6InterfaceFacts {
    $adapters = Invoke-OptionalQuery 'adaptadores para IPv6' { Get-NetAdapter -ErrorAction Stop }
    $ipInterfaces = Invoke-OptionalQuery 'interfaces IPv6' { Get-NetIPInterface -AddressFamily IPv6 -ErrorAction Stop }
    $addresses = Invoke-OptionalQuery 'direcciones IPv6' { Get-NetIPAddress -AddressFamily IPv6 -ErrorAction Stop }
    $routes = Invoke-OptionalQuery 'rutas IPv6 por defecto' {
        Get-NetRoute -AddressFamily IPv6 -DestinationPrefix '::/0' -ErrorAction Stop |
            Where-Object { [string]$_.State -ne 'Invalid' }
    }

    $adapterByIndex = @{}
    foreach ($adapter in $adapters) {
        $index = [int](Get-PropertyValue $adapter 'ifIndex' -Default -1)
        if ($index -ge 0) { $adapterByIndex[$index] = $adapter }
    }

    $facts = New-Object System.Collections.ArrayList
    foreach ($ipInterface in $ipInterfaces) {
        $index = [int](Get-PropertyValue $ipInterface 'InterfaceIndex' -Default -1)
        $alias = [string](Get-PropertyValue $ipInterface 'InterfaceAlias' -Default '')
        if ($index -lt 0 -or $index -eq 1 -or $alias -match '(?i)Loopback|Bucle') { continue }

        $adapter = $null
        if ($adapterByIndex.ContainsKey($index)) { $adapter = $adapterByIndex[$index] }
        $interfaceAddresses = @($addresses | Where-Object { [int]$_.InterfaceIndex -eq $index })
        $usableAddresses = @($interfaceAddresses | Where-Object {
            $ip = [string]$_.IPAddress
            $state = [string](Get-PropertyValue $_ 'AddressState' -Default 'Preferred')
            $ip -and $ip -ne '::' -and $ip -ne '::1' -and
            $ip -notmatch '(?i)^fe[89ab][0-9a-f]:' -and $ip -notmatch '(?i)^ff' -and
            $state -notin @('Invalid', 'Duplicate', 'Tentative')
        })
        $interfaceRoutes = @($routes | Where-Object { [int]$_.InterfaceIndex -eq $index })
        $connectionState = [string](Get-PropertyValue $ipInterface 'ConnectionState' -Default 'Unknown')
        $adapterStatus = [string](Get-PropertyValue $adapter 'Status' -Default 'Unknown')

        [void]$facts.Add([pscustomobject][ordered]@{
            InterfaceIndex  = $index
            InterfaceAlias  = $alias
            InterfaceGuid   = [string](Get-PropertyValue $adapter 'InterfaceGuid' -Default '')
            Status          = $adapterStatus
            ConnectionState = $connectionState
            IsUp            = ($connectionState -eq 'Connected' -or $adapterStatus -eq 'Up')
            IPv6Addresses   = @($interfaceAddresses | ForEach-Object { [string]$_.IPAddress })
            UsableAddresses = @($usableAddresses | ForEach-Object { [string]$_.IPAddress })
            HasUsableIPv6   = ($usableAddresses.Count -gt 0)
            HasDefaultRoute = ($interfaceRoutes.Count -gt 0)
            Gateways        = @($interfaceRoutes | ForEach-Object { [string]$_.NextHop } | Select-Object -Unique)
        })
    }
    return @($facts)
}

function Select-ExactInterfaceScope {
    param(
        [Parameter(Mandatory = $true)][AllowEmptyCollection()]$Items,
        [AllowNull()][string]$Alias
    )
    if ([string]::IsNullOrWhiteSpace($Alias)) { return @($Items) }
    return @($Items | Where-Object {
        [string]::Equals([string]$_.InterfaceAlias, $Alias, [StringComparison]::OrdinalIgnoreCase)
    })
}

function Save-InitialSnapshot {
    Write-Log -Message 'Capturando configuracion inicial y evidencia de red...'

    $adapters = Invoke-OptionalQuery 'adaptadores' {
        Get-NetAdapter -ErrorAction Stop | Select-Object Name, InterfaceAlias, InterfaceDescription,
            ifIndex, Status, MacAddress, LinkSpeed, MediaType, PhysicalMediaType,
            HardwareInterface, DriverInformation, DriverFileName, DriverVersion, DriverDate
    }
    $statistics = Invoke-OptionalQuery 'estadisticas de adaptadores' {
        Get-NetAdapterStatistics -ErrorAction Stop | Select-Object Name, InterfaceDescription,
            ReceivedBytes, SentBytes, ReceivedUnicastPackets, SentUnicastPackets,
            ReceivedDiscardedPackets, OutboundDiscardedPackets,
            ReceivedPacketErrors, OutboundPacketErrors
    }
    $profiles = Invoke-OptionalQuery 'perfiles de conexion' {
        Get-NetConnectionProfile -ErrorAction Stop | Select-Object Name, InterfaceAlias,
            InterfaceIndex, NetworkCategory, IPv4Connectivity, IPv6Connectivity
    }
    $ipInterfaces = Invoke-OptionalQuery 'interfaces IP' {
        Get-NetIPInterface -ErrorAction Stop | Select-Object InterfaceAlias, InterfaceIndex,
            AddressFamily, ConnectionState, Dhcp, InterfaceMetric, NlMtu, WeakHostSend, WeakHostReceive
    }
    $ipAddresses = Invoke-OptionalQuery 'direcciones IP' {
        Get-NetIPAddress -ErrorAction Stop | Select-Object InterfaceAlias, InterfaceIndex,
            AddressFamily, IPAddress, PrefixLength, PrefixOrigin, SuffixOrigin, AddressState
    }
    $dns = Invoke-OptionalQuery 'configuracion DNS' {
        Get-DnsClientServerAddress -ErrorAction Stop | Select-Object InterfaceAlias,
            InterfaceIndex, AddressFamily, ServerAddresses
    }
    $defaultRoutes = Invoke-OptionalQuery 'rutas por defecto' {
        Get-NetRoute -ErrorAction Stop | Where-Object {
            $_.DestinationPrefix -eq '0.0.0.0/0' -or $_.DestinationPrefix -eq '::/0'
        } | Select-Object InterfaceAlias, InterfaceIndex, AddressFamily, DestinationPrefix,
            NextHop, RouteMetric, ifMetric, State, PolicyStore
    }
    $drivers = Invoke-OptionalQuery 'drivers de red' {
        Get-CimInstance -ClassName Win32_PnPSignedDriver -Filter "DeviceClass = 'NET'" -ErrorAction Stop |
            Select-Object DeviceName, Manufacturer, DriverProviderName, DriverVersion,
                DriverDate, InfName, IsSigned, Signer
    }
    $dhcpConfigurations = Invoke-OptionalQuery 'estado y concesiones DHCP' {
        Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled = TRUE' -ErrorAction Stop |
            Select-Object Description, SettingID, InterfaceIndex, DHCPEnabled, DHCPServer,
                DHCPLeaseObtained, DHCPLeaseExpires, IPAddress, IPSubnet,
                DefaultIPGateway, DNSServerSearchOrder
    }

    $winHttpProxy = $null
    try {
        $winHttpRaw = & (Get-SystemToolPath -Name 'netsh.exe') winhttp show proxy 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) { throw "netsh winhttp show proxy devolvio $LASTEXITCODE" }
        $winHttpProxy = [pscustomobject][ordered]@{
            QuerySucceeded = $true
            Summary        = Get-RedactedProxySummary -RawValue $winHttpRaw
            Note           = 'La salida nativa completa no se persiste para evitar exponer credenciales o bypass internos.'
        }
    }
    catch {
        $winHttpProxy = [pscustomobject][ordered]@{
            QuerySucceeded = $false
            Summary        = $null
            ErrorType      = $_.Exception.GetType().FullName
        }
    }

    $userProxy = $null
    try {
        $userProxyRaw = Get-ItemProperty -LiteralPath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Internet Settings' -ErrorAction Stop
        $userProxy = [pscustomobject][ordered]@{
            QuerySucceeded = $true
            ProxyEnabled   = ([int](Get-PropertyValue $userProxyRaw 'ProxyEnable' -Default 0) -ne 0)
            Proxy          = Get-RedactedProxySummary -RawValue ([string](Get-PropertyValue $userProxyRaw 'ProxyServer' -Default ''))
            ProxyOverride  = Get-RedactedListPresence -RawValue ([string](Get-PropertyValue $userProxyRaw 'ProxyOverride' -Default ''))
            Pac            = Get-RedactedUriDescriptor -Address ([string](Get-PropertyValue $userProxyRaw 'AutoConfigURL' -Default ''))
            AutoDetect     = ([int](Get-PropertyValue $userProxyRaw 'AutoDetect' -Default 0) -ne 0)
        }
    }
    catch {
        $userProxy = [pscustomobject]@{
            QuerySucceeded = $false
            ErrorType      = $_.Exception.GetType().FullName
        }
    }

    $environmentProxy = [pscustomobject][ordered]@{
        Http    = Get-RedactedProxySummary -RawValue ([Environment]::GetEnvironmentVariable('HTTP_PROXY', 'Process'))
        Https   = Get-RedactedProxySummary -RawValue ([Environment]::GetEnvironmentVariable('HTTPS_PROXY', 'Process'))
        NoProxy = Get-RedactedListPresence -RawValue ([Environment]::GetEnvironmentVariable('NO_PROXY', 'Process'))
    }

    $remoteEvidence = @(Get-RemoteSessionEvidence)
    $snapshot = [pscustomobject][ordered]@{
        CapturedAt        = (Get-Date).ToString('o')
        ComputerName      = [Environment]::MachineName
        UserName          = [Security.Principal.WindowsIdentity]::GetCurrent().Name
        IsAdministrator   = Test-IsAdministrator
        PowerShellVersion = $PSVersionTable.PSVersion.ToString()
        Adapters          = @($adapters)
        AdapterStatistics = @($statistics)
        Profiles          = @($profiles)
        IpInterfaces      = @($ipInterfaces)
        IpAddresses       = @($ipAddresses)
        DnsServers        = @($dns)
        DefaultRoutes     = @($defaultRoutes)
        DhcpConfigurations = @($dhcpConfigurations)
        NetworkDrivers    = @($drivers)
        Proxy             = [pscustomobject]@{
            WinHttp        = $winHttpProxy
            CurrentUser    = $userProxy
            Environment    = $environmentProxy
        }
        RemoteSessions    = @($remoteEvidence)
    }

    Write-JsonFile -Value $snapshot -Path (Join-Path $script:SessionPath 'snapshot-initial.json') -Depth 12
    $adapters | Export-Csv -LiteralPath (Join-Path $script:SessionPath 'adapters.csv') -NoTypeInformation -Encoding UTF8
    $statistics | Export-Csv -LiteralPath (Join-Path $script:SessionPath 'adapter-statistics-initial.csv') -NoTypeInformation -Encoding UTF8
    $defaultRoutes | Export-Csv -LiteralPath (Join-Path $script:SessionPath 'default-routes.csv') -NoTypeInformation -Encoding UTF8

    # netsh WLAN se conserva en bruto: su texto esta localizado y parsearlo seria fragil.
    try {
        & (Get-SystemToolPath -Name 'netsh.exe') wlan show interfaces 2>&1 |
            Out-File -LiteralPath (Join-Path $script:SessionPath 'wifi-interfaces-raw.txt') -Encoding UTF8
        & (Get-SystemToolPath -Name 'netsh.exe') wlan show drivers 2>&1 |
            Out-File -LiteralPath (Join-Path $script:SessionPath 'wifi-drivers-raw.txt') -Encoding UTF8
    }
    catch {
        Write-Log -Level WARN -Color Yellow -Message ("No se pudo capturar evidencia WLAN: {0}" -f $_.Exception.Message)
    }

    return $snapshot
}

function Test-TcpEndpoint {
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Port,
        [Parameter(Mandatory = $true)][int]$TimeoutMs
    )

    $client = New-Object Net.Sockets.TcpClient
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $errorText = $null
    $succeeded = $false
    $asyncResult = $null
    try {
        $asyncResult = $client.BeginConnect($ComputerName, $Port, $null, $null)
        if (-not $asyncResult.AsyncWaitHandle.WaitOne($TimeoutMs, $false)) {
            throw "timeout de ${TimeoutMs}ms"
        }
        $client.EndConnect($asyncResult)
        $succeeded = $true
    }
    catch {
        $errorText = $_.Exception.Message
    }
    finally {
        $stopwatch.Stop()
        if ($null -ne $asyncResult) {
            try { $asyncResult.AsyncWaitHandle.Close() } catch { }
        }
        $client.Close()
    }

    return [pscustomobject][ordered]@{
        Target     = $ComputerName
        Port       = $Port
        Succeeded  = $succeeded
        DurationMs = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
        Error      = $errorText
    }
}

function Test-LocalNetworkStack {
    $icmpResponded = $false
    try { $icmpResponded = [bool](Test-Connection -ComputerName '127.0.0.1' -Count 1 -Quiet -ErrorAction SilentlyContinue) } catch { }

    $socketBindSucceeded = $false
    $socketErrorType = $null
    $socket = $null
    try {
        $socket = New-Object -TypeName Net.Sockets.Socket -ArgumentList @(
            [Net.Sockets.AddressFamily]::InterNetwork,
            [Net.Sockets.SocketType]::Stream,
            [Net.Sockets.ProtocolType]::Tcp
        )
        $endpoint = New-Object -TypeName Net.IPEndPoint -ArgumentList @([Net.IPAddress]::Loopback, 0)
        $socket.Bind($endpoint)
        $socketBindSucceeded = $true
    }
    catch {
        $socketErrorType = $_.Exception.GetType().FullName
    }
    finally {
        if ($null -ne $socket) { try { $socket.Close() } catch { } }
    }

    return [pscustomobject][ordered]@{
        # El bind TCP es la prueba autoritativa para el subsistema de sockets.
        # ICMP por si solo no puede ocultar un fallo de Winsock/TCP local.
        Succeeded           = $socketBindSucceeded
        PartiallyObserved   = ($icmpResponded -or $socketBindSucceeded)
        IcmpResponded       = $icmpResponded
        SocketBindSucceeded = $socketBindSucceeded
        SocketErrorType     = $socketErrorType
        Note                = 'ICMP puede estar filtrado; el bind TCP local gobierna el estado de la pila de sockets.'
    }
}

function Test-IcmpQuality {
    param(
        [Parameter(Mandatory = $true)][string]$ComputerName,
        [Parameter(Mandatory = $true)][int]$Samples
    )

    $replies = @()
    try {
        $replies = @(Test-Connection -ComputerName $ComputerName -Count $Samples -ErrorAction SilentlyContinue)
    }
    catch { }

    $times = @($replies | ForEach-Object { Get-PropertyValue $_ 'ResponseTime' } | Where-Object { $null -ne $_ })
    $received = $times.Count
    $lossPercent = [math]::Round((($Samples - $received) * 100.0) / $Samples, 1)
    $average = $null
    $minimum = $null
    $maximum = $null
    if ($received -gt 0) {
        $measure = $times | Measure-Object -Average -Minimum -Maximum
        $average = [math]::Round([double]$measure.Average, 1)
        $minimum = [math]::Round([double]$measure.Minimum, 1)
        $maximum = [math]::Round([double]$measure.Maximum, 1)
    }

    return [pscustomobject][ordered]@{
        Target                    = $ComputerName
        Sent                      = $Samples
        Received                  = $received
        LossPercent               = $lossPercent
        AverageMs                 = $average
        MinimumMs                 = $minimum
        MaximumMs                 = $maximum
        IcmpBlockedOrUnavailable  = ($received -eq 0)
    }
}

function Test-DnsResolution {
    param([Parameter(Mandatory = $true)][string]$Name)

    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $addresses = @()
    $errorText = $null
    try {
        $records = @(Resolve-DnsName -Name $Name -DnsOnly -ErrorAction Stop |
            Where-Object { $_.Type -eq 'A' -or $_.Type -eq 'AAAA' })
        $addresses = @($records | ForEach-Object { [string](Get-PropertyValue $_ 'IPAddress' -Default '') } |
            Where-Object { $_ } | Select-Object -Unique)
    }
    catch {
        $errorText = $_.Exception.Message
    }
    finally {
        $stopwatch.Stop()
    }

    return [pscustomobject][ordered]@{
        Target     = $Name
        Succeeded  = ($addresses.Count -gt 0)
        DurationMs = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
        Addresses  = @($addresses)
        Error      = $errorText
    }
}

function Test-HttpsEndpoint {
    param([Parameter(Mandatory = $true)][string]$Address)

    $targetDescriptor = Get-RedactedUriDescriptor -Address $Address
    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $statusCode = $null
    $errorType = $null
    $webExceptionStatus = $null
    $succeeded = $false
    $transportObserved = $false
    $proxyAuthenticationRequired = $false
    $externalServiceError = $false
    $originalProtocol = [Net.ServicePointManager]::SecurityProtocol
    try {
        [Net.ServicePointManager]::SecurityProtocol = $originalProtocol -bor [Net.SecurityProtocolType]::Tls12
        # No se siguen redirecciones: recibir 3xx ya demuestra que el endpoint HTTPS
        # respondio y evita terminar inadvertidamente en HTTP o descargar contenido.
        $response = Invoke-WebRequest -Uri $Address -Method Head -UseBasicParsing -TimeoutSec 8 -MaximumRedirection 0 -ErrorAction Stop
        $statusCode = [int]$response.StatusCode
        $transportObserved = ($statusCode -ge 200 -and $statusCode -lt 600)
        $proxyAuthenticationRequired = ($statusCode -eq 407)
        $externalServiceError = ($statusCode -ge 500 -and $statusCode -lt 600)
        $succeeded = ($transportObserved -and -not $proxyAuthenticationRequired -and -not $externalServiceError)
    }
    catch {
        # Una respuesta HTTP 4xx/5xx a HEAD igualmente prueba DNS, TCP, TLS y HTTP;
        # 5xx se informa como servicio externo, no como falla de transporte local.
        # No se usa GET como fallback porque podria descargar contenido innecesario.
        $errorType = $_.Exception.GetType().FullName
        $webExceptionStatus = [string](Get-PropertyValue $_.Exception 'Status' -Default '')
        $webResponse = Get-PropertyValue $_.Exception 'Response'
        if ($null -ne $webResponse) {
            $rawStatus = Get-PropertyValue $webResponse 'StatusCode'
            if ($null -ne $rawStatus) {
                $statusCode = [int]$rawStatus
                $transportObserved = ($statusCode -ge 200 -and $statusCode -lt 600)
                $proxyAuthenticationRequired = ($statusCode -eq 407)
                $externalServiceError = ($statusCode -ge 500 -and $statusCode -lt 600)
                $succeeded = ($transportObserved -and -not $proxyAuthenticationRequired -and -not $externalServiceError)
            }
        }
    }
    finally {
        [Net.ServicePointManager]::SecurityProtocol = $originalProtocol
        $stopwatch.Stop()
    }

    return [pscustomobject][ordered]@{
        Target                      = $targetDescriptor
        Succeeded                   = $succeeded
        TransportObserved           = $transportObserved
        ProxyAuthenticationRequired = $proxyAuthenticationRequired
        ExternalServiceError        = $externalServiceError
        StatusCode                  = $statusCode
        DurationMs                  = [math]::Round($stopwatch.Elapsed.TotalMilliseconds, 1)
        ErrorType                   = $errorType
        WebExceptionStatus          = $webExceptionStatus
    }
}

function Get-GatewayEvidence {
    param([Parameter(Mandatory = $true)][AllowEmptyCollection()]$InterfaceFacts)

    $results = New-Object System.Collections.ArrayList
    foreach ($fact in $InterfaceFacts) {
        foreach ($gateway in @($fact.Gateways)) {
            $ping = $false
            try { $ping = [bool](Test-Connection -ComputerName $gateway -Count 2 -Quiet -ErrorAction SilentlyContinue) } catch { }

            $neighborState = $null
            try {
                $neighbor = Get-NetNeighbor -InterfaceIndex $fact.InterfaceIndex -IPAddress $gateway -ErrorAction Stop |
                    Select-Object -First 1
                $neighborState = [string](Get-PropertyValue $neighbor 'State')
            }
            catch { }

            $evidence = 'Inconclusive'
            if ($ping -or $neighborState -eq 'Reachable') {
                $evidence = 'Reachable'
            }
            elseif ($neighborState -in @('Unreachable', 'Incomplete')) {
                $evidence = 'Unreachable'
            }

            [void]$results.Add([pscustomobject][ordered]@{
                InterfaceIndex = $fact.InterfaceIndex
                InterfaceAlias = $fact.InterfaceAlias
                Gateway        = $gateway
                IcmpResponded  = $ping
                NeighborState  = $neighborState
                Evidence       = $evidence
            })
        }
    }
    return @($results)
}

function Get-AdapterCounterSample {
    $items = Invoke-OptionalQuery 'contadores de adaptadores' { Get-NetAdapterStatistics -ErrorAction Stop }
    $result = @{}
    foreach ($item in $items) {
        $name = [string](Get-PropertyValue $item 'Name' -Default '')
        if (-not $name) { continue }
        $result[$name] = [pscustomobject]@{
            ReceivedBytes             = [uint64](Get-PropertyValue $item 'ReceivedBytes' -Default 0)
            SentBytes                 = [uint64](Get-PropertyValue $item 'SentBytes' -Default 0)
            ReceivedPacketErrors      = [uint64](Get-PropertyValue $item 'ReceivedPacketErrors' -Default 0)
            OutboundPacketErrors      = [uint64](Get-PropertyValue $item 'OutboundPacketErrors' -Default 0)
            ReceivedDiscardedPackets  = [uint64](Get-PropertyValue $item 'ReceivedDiscardedPackets' -Default 0)
            OutboundDiscardedPackets  = [uint64](Get-PropertyValue $item 'OutboundDiscardedPackets' -Default 0)
        }
    }
    return $result
}

function Get-AdapterCounterDeltas {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Before,
        [Parameter(Mandatory = $true)][hashtable]$After,
        [string[]]$RelevantAliases = @(),
        [double]$SampleMilliseconds = 0
    )

    $deltas = New-Object System.Collections.ArrayList
    foreach ($name in $After.Keys) {
        if (-not $Before.ContainsKey($name)) { continue }
        if ($RelevantAliases.Count -gt 0 -and $RelevantAliases -notcontains $name) { continue }
        $counterReset = (
            $After[$name].ReceivedPacketErrors -lt $Before[$name].ReceivedPacketErrors -or
            $After[$name].OutboundPacketErrors -lt $Before[$name].OutboundPacketErrors -or
            $After[$name].ReceivedDiscardedPackets -lt $Before[$name].ReceivedDiscardedPackets -or
            $After[$name].OutboundDiscardedPackets -lt $Before[$name].OutboundDiscardedPackets
        )
        $entry = [pscustomobject][ordered]@{
            Name                      = $name
            SampleMilliseconds        = [math]::Round($SampleMilliseconds, 1)
            ReceivedBytesDelta        = [math]::Max(0, ([int64]$After[$name].ReceivedBytes - [int64]$Before[$name].ReceivedBytes))
            SentBytesDelta            = [math]::Max(0, ([int64]$After[$name].SentBytes - [int64]$Before[$name].SentBytes))
            ReceivedPacketErrorsDelta = [math]::Max(0, ([int64]$After[$name].ReceivedPacketErrors - [int64]$Before[$name].ReceivedPacketErrors))
            OutboundPacketErrorsDelta = [math]::Max(0, ([int64]$After[$name].OutboundPacketErrors - [int64]$Before[$name].OutboundPacketErrors))
            ReceivedDiscardsDelta     = [math]::Max(0, ([int64]$After[$name].ReceivedDiscardedPackets - [int64]$Before[$name].ReceivedDiscardedPackets))
            OutboundDiscardsDelta     = [math]::Max(0, ([int64]$After[$name].OutboundDiscardedPackets - [int64]$Before[$name].OutboundDiscardedPackets))
            CounterResetDetected      = $counterReset
        }
        [void]$deltas.Add($entry)
    }
    return @($deltas)
}

function Invoke-NetworkDiagnosis {
    param(
        [Parameter(Mandatory = $true)][string]$Stage,
        [switch]$VerificationPendingRestart
    )

    Write-Log -Message ("Diagnostico por capas: {0}" -f $Stage)
    $allFacts = @(Get-InterfaceFacts)
    $allIpv6Facts = @(Get-Ipv6InterfaceFacts)
    $facts = @(Select-ExactInterfaceScope -Items $allFacts -Alias $InterfaceAlias)
    $ipv6Facts = @(Select-ExactInterfaceScope -Items $allIpv6Facts -Alias $InterfaceAlias)
    if (-not [string]::IsNullOrWhiteSpace($InterfaceAlias) -and $facts.Count -eq 0 -and $ipv6Facts.Count -eq 0) {
        throw 'El InterfaceAlias exacto solicitado no existe en las interfaces IP consultables.'
    }

    $scopeRequested = -not [string]::IsNullOrWhiteSpace($InterfaceAlias)
    if ($scopeRequested) {
        Write-Log -Level WARN -Color Yellow -Message ("Scope local exacto: {0}. DNS/TCP/HTTPS son pruebas globales y Windows puede enrutarlas por otra interfaz." -f $InterfaceAlias)
    }

    $upFacts = @($facts | Where-Object { $_.IsUp })
    $validFacts = @($upFacts | Where-Object { $_.HasValidIPv4 })
    $problemScopeFacts = if (-not [string]::IsNullOrWhiteSpace($InterfaceAlias)) {
        @($upFacts)
    }
    else {
        @($upFacts | Where-Object { $_.DhcpEnabled -or $_.HardwareInterface -or $_.HasDefaultRoute })
    }
    $dhcpProblems = @($problemScopeFacts | Where-Object { $_.DhcpEnabled -and (-not $_.HasValidIPv4 -or $_.HasApipa) })
    $apipaFacts = @($problemScopeFacts | Where-Object { $_.HasApipa -and ($_.DhcpEnabled -or $_.HardwareInterface -or $_.HasDefaultRoute) })
    $upIpv6Facts = @($ipv6Facts | Where-Object { $_.IsUp })
    $usableIpv6Facts = @($upIpv6Facts | Where-Object { $_.HasUsableIPv6 -and $_.HasDefaultRoute })

    $relevantAliases = @()
    if ($scopeRequested) {
        $relevantAliases = @($InterfaceAlias)
    }
    else {
        $relevantAliases = @($validFacts | Where-Object { $_.HasDefaultRoute } | ForEach-Object { $_.InterfaceAlias })
        $relevantAliases += @($usableIpv6Facts | ForEach-Object { $_.InterfaceAlias })
        if ($relevantAliases.Count -eq 0) { $relevantAliases = @($upFacts | ForEach-Object { $_.InterfaceAlias }) }
        $relevantAliases = @($relevantAliases | Where-Object { $_ } | Select-Object -Unique)
    }

    $counterBefore = Get-AdapterCounterSample
    $trafficTimer = [Diagnostics.Stopwatch]::StartNew()

    $localStackTest = Test-LocalNetworkStack
    $loopbackOk = [bool]$localStackTest.Succeeded

    $gatewayEvidence = @(Get-GatewayEvidence -InterfaceFacts $validFacts)
    $icmpResults = @($IpTargets | ForEach-Object { Test-IcmpQuality -ComputerName $_ -Samples $IcmpSamples })
    $directTcpResults = @($IpTargets | ForEach-Object { Test-TcpEndpoint -ComputerName $_ -Port 443 -TimeoutMs $TcpTimeoutMs })
    $dnsResults = @($DnsTargets | ForEach-Object { Test-DnsResolution -Name $_ })
    $namedTcpResults = @($DnsTargets | ForEach-Object { Test-TcpEndpoint -ComputerName $_ -Port 443 -TimeoutMs $TcpTimeoutMs })
    $httpsResults = @($HttpsTargets | ForEach-Object { Test-HttpsEndpoint -Address $_ })

    $trafficTimer.Stop()
    $counterAfter = Get-AdapterCounterSample
    $counterDeltas = @(Get-AdapterCounterDeltas -Before $counterBefore -After $counterAfter -RelevantAliases $relevantAliases -SampleMilliseconds $trafficTimer.Elapsed.TotalMilliseconds)

    $hasDefaultRoute = (@($validFacts | Where-Object { $_.HasDefaultRoute }).Count -gt 0)
    $hasTestableGateway = (@($validFacts | Where-Object { $_.HasDefaultRoute -and $_.Gateways.Count -gt 0 }).Count -gt 0)
    $hasOnLinkDefaultRoute = (@($validFacts | Where-Object { $_.HasOnLinkDefaultRoute }).Count -gt 0)
    $gatewayReachable = (@($gatewayEvidence | Where-Object { $_.Evidence -eq 'Reachable' }).Count -gt 0)
    $gatewayUnreachable = ($gatewayEvidence.Count -gt 0 -and
        @($gatewayEvidence | Where-Object { $_.Evidence -ne 'Unreachable' }).Count -eq 0)
    $icmpSuccessCount = @($icmpResults | Where-Object { $_.Received -gt 0 }).Count
    $directTcpSuccessCount = @($directTcpResults | Where-Object { $_.Succeeded }).Count
    $dnsSuccessCount = @($dnsResults | Where-Object { $_.Succeeded }).Count
    $namedTcpSuccessCount = @($namedTcpResults | Where-Object { $_.Succeeded }).Count
    $httpsSuccessCount = @($httpsResults | Where-Object { $_.Succeeded }).Count
    $httpsTransportCount = @($httpsResults | Where-Object { $_.TransportObserved }).Count
    $httpsExternalServiceErrorCount = @($httpsResults | Where-Object { $_.ExternalServiceError }).Count
    $proxyAuthenticationRequired = (@($httpsResults | Where-Object { $_.ProxyAuthenticationRequired }).Count -gt 0)
    $icmpObserved = ($icmpSuccessCount -gt 0)
    $directTcpOk = ($directTcpSuccessCount -gt 0)
    $dnsOk = ($dnsSuccessCount -gt 0)
    $namedTcpOk = ($namedTcpSuccessCount -gt 0)
    $httpsOk = ($httpsSuccessCount -gt 0)
    $httpsTransportObserved = ($httpsTransportCount -gt 0)
    $externalServiceErrorObserved = ($httpsExternalServiceErrorCount -gt 0)
    $externalIpEvidence = ($icmpObserved -or $directTcpOk)
    $globalFunctionalWithoutIpv4 = ($validFacts.Count -eq 0 -and $dnsOk -and $httpsOk)
    $ipv6OnlyFunctional = ($globalFunctionalWithoutIpv4 -and $usableIpv6Facts.Count -gt 0)
    $unboundFunctionalWithoutIpv4 = ($globalFunctionalWithoutIpv4 -and -not $scopeRequested -and $usableIpv6Facts.Count -eq 0)

    $classifications = New-Object System.Collections.ArrayList
    $primary = 'Healthy'
    if (-not $loopbackOk) {
        $primary = 'LocalStack'
        [void]$classifications.Add('La prueba local de loopback no respondio; evidencia compatible con una falla de pila local.')
    }
    elseif ($ipv6OnlyFunctional) {
        $primary = 'IPv6Only'
        [void]$classifications.Add('DNS y HTTPS resultaron operativos sin IPv4 valida; alcance funcional observado por IPv6.')
    }
    elseif ($unboundFunctionalWithoutIpv4) {
        $primary = 'GlobalConnectivityWithoutIPv4Evidence'
        [void]$classifications.Add('DNS y HTTPS globales resultaron operativos sin IPv4 valida observada; no se pudo atribuir la ruta a una interfaz IPv6 concreta.')
    }
    elseif (($upFacts.Count + $upIpv6Facts.Count) -eq 0) {
        $primary = 'AdapterLink'
        [void]$classifications.Add('No se observo una interfaz del scope con enlace activo.')
    }
    elseif ($validFacts.Count -eq 0 -and $dhcpProblems.Count -gt 0) {
        $primary = 'DHCP'
        [void]$classifications.Add('Se observo DHCP sin IPv4 valida o con APIPA en el scope; confirmar servidor/alcance DHCP.')
    }
    elseif ($validFacts.Count -eq 0) {
        $primary = 'LocalIpConfiguration'
        [void]$classifications.Add('No se observo IPv4 valida en interfaces activas del scope.')
    }
    elseif (-not $hasDefaultRoute -and ($scopeRequested -or -not $httpsOk)) {
        $primary = 'GatewayLAN'
        [void]$classifications.Add('No se observo ruta/gateway IPv4 por defecto en el scope.')
    }
    elseif ($gatewayUnreachable -and ($scopeRequested -or (-not $externalIpEvidence -and -not $httpsOk))) {
        $primary = 'GatewayLAN'
        [void]$classifications.Add('Gateway sin ICMP ni vecino Reachable y sin conectividad externa; evidencia compatible con LAN/gateway.')
    }
    elseif (-not $externalIpEvidence -and -not $httpsOk -and -not $httpsTransportObserved) {
        $primary = 'InternetISP'
        [void]$classifications.Add('No se observo salida IP directa ni HTTPS; revisar politica perimetral y proveedor antes de reparar localmente.')
    }
    elseif (-not $dnsOk -and $externalIpEvidence -and -not $httpsOk) {
        $primary = 'DNS'
        [void]$classifications.Add('La salida IP respondio pero ninguno de los targets DNS resolvio; revisar DNS/VPN/politica.')
    }
    elseif ($proxyAuthenticationRequired -and -not $httpsOk) {
        $primary = 'HttpsProxy'
        [void]$classifications.Add('El proxy respondio HTTP 407: transporte alcanzable, autenticacion de proxy requerida.')
    }
    elseif ($externalServiceErrorObserved -and -not $httpsOk) {
        $primary = 'ExternalService'
        [void]$classifications.Add('HTTPS completo DNS/TCP/TLS/HTTP, pero los endpoints devolvieron 5xx; evidencia de servicio externo, no de falla local de transporte.')
    }
    elseif (-not $httpsOk) {
        $primary = 'HttpsProxy'
        [void]$classifications.Add('No se completo HTTPS en los targets; revisar proxy, TLS y firewall sin reset local automatico.')
    }
    elseif (-not $dnsOk -or (-not $hasDefaultRoute -and $validFacts.Count -gt 0)) {
        $primary = 'AlternativePath'
        [void]$classifications.Add('HTTPS funciona por una ruta alternativa, cache o proxy, mientras una capa directa DNS/IPv4 no quedo validada.')
    }
    else {
        [void]$classifications.Add('Conectividad funcional de extremo a extremo observada en las pruebas.')
    }

    $qualityWarnings = New-Object System.Collections.ArrayList
    if ($scopeRequested) {
        [void]$qualityWarnings.Add('Scope local activo: DNS/TCP/HTTPS globales no estan vinculados al alias; el resultado extremo a extremo queda como maximo Degraded.')
    }
    if ($unboundFunctionalWithoutIpv4) {
        [void]$qualityWarnings.Add('La conectividad global funciona, pero no se pudo vincular a una interfaz IPv6 concreta; estado agregado inconcluso.')
    }
    $dhcpApipaProblemCount = @($dhcpProblems + $apipaFacts | Select-Object -ExpandProperty InterfaceIndex -Unique).Count
    if ($dhcpApipaProblemCount -gt 0) {
        [void]$qualityWarnings.Add(("Hay {0} interfaz(es) activa(s) del scope con DHCP sin IPv4 valida o con APIPA." -f $dhcpApipaProblemCount))
    }
    if ($scopeRequested -and $gatewayEvidence.Count -gt 0 -and
        @($gatewayEvidence | Where-Object { $_.Evidence -eq 'Inconclusive' }).Count -eq $gatewayEvidence.Count) {
        [void]$qualityWarnings.Add('El gateway del scope quedo inconcluso; las pruebas DNS/HTTPS globales no demuestran que usaran esta interfaz.')
    }
    if ($icmpSuccessCount -gt 0 -and $icmpSuccessCount -lt $icmpResults.Count) {
        [void]$qualityWarnings.Add('Los targets ICMP respondieron parcialmente; el resultado faltante puede deberse a filtrado y no prueba por si solo una falla.')
    }
    if ($directTcpSuccessCount -gt 0 -and $directTcpSuccessCount -lt $directTcpResults.Count) {
        [void]$qualityWarnings.Add('Los targets IPv4 TCP 443 respondieron parcialmente.')
    }
    if ($dnsSuccessCount -gt 0 -and $dnsSuccessCount -lt $dnsResults.Count) {
        [void]$qualityWarnings.Add('La resolucion DNS fue parcial entre los targets configurados.')
    }
    if ($namedTcpSuccessCount -gt 0 -and $namedTcpSuccessCount -lt $namedTcpResults.Count) {
        [void]$qualityWarnings.Add('La conectividad TCP 443 por nombre fue parcial entre los targets.')
    }
    if ($httpsSuccessCount -gt 0 -and $httpsSuccessCount -lt $httpsResults.Count) {
        [void]$qualityWarnings.Add('HTTPS respondio parcialmente entre los targets configurados.')
    }
    if ($httpsExternalServiceErrorCount -gt 0) {
        [void]$qualityWarnings.Add(("{0} endpoint(s) HTTPS devolvieron 5xx: el transporte funciono, pero el servicio remoto no estaba disponible." -f $httpsExternalServiceErrorCount))
    }
    foreach ($icmp in $icmpResults) {
        if ($IcmpSamples -ge 6 -and $icmp.Received -gt 0 -and $icmp.LossPercent -ge 50) {
            [void]$qualityWarnings.Add(("La muestra breve de {0} ICMP observo {1}% de perdida hacia {2}; confirmar con una prueba sostenida antes de optimizar." -f $IcmpSamples, $icmp.LossPercent, $icmp.Target))
        }
        if ($IcmpSamples -ge 6 -and $icmp.Received -ge 4 -and $null -ne $icmp.AverageMs -and $icmp.AverageMs -ge 250) {
            [void]$qualityWarnings.Add(("La muestra breve observo latencia ICMP media elevada ({0} ms) hacia {1}; confirmar de forma sostenida." -f $icmp.AverageMs, $icmp.Target))
        }
    }
    foreach ($dnsTest in $dnsResults) {
        if ($dnsTest.Succeeded -and $dnsTest.DurationMs -ge 1500) {
            [void]$qualityWarnings.Add(("Resolucion DNS lenta ({0} ms) para {1}." -f $dnsTest.DurationMs, $dnsTest.Target))
        }
    }
    foreach ($tcpTest in @($directTcpResults + $namedTcpResults)) {
        if ($tcpTest.Succeeded -and $tcpTest.DurationMs -ge 2000) {
            [void]$qualityWarnings.Add(("Conexion TCP 443 lenta ({0} ms) hacia {1}." -f $tcpTest.DurationMs, $tcpTest.Target))
        }
    }
    foreach ($httpsTest in $httpsResults) {
        if ($httpsTest.Succeeded -and $httpsTest.DurationMs -ge 5000) {
            [void]$qualityWarnings.Add(("Transaccion HTTPS lenta ({0} ms) hacia {1}." -f $httpsTest.DurationMs, $httpsTest.Target.Redacted))
        }
    }
    # Los contadores se preservan como evidencia, pero sin denominador de paquetes
    # no gobiernan por si solos Healthy/Degraded.

    $noIpv4ButOperational = ($ipv6OnlyFunctional -or $unboundFunctionalWithoutIpv4)
    $ipv4LayerStatus = if ($validFacts.Count -gt 0) { 'Pass' }
                       elseif ($noIpv4ButOperational) { 'NotApplicable' }
                       else { 'Fail' }
    $gatewayLayerStatus = if ($validFacts.Count -eq 0 -and $noIpv4ButOperational) { 'NotApplicable' }
                          elseif (-not $hasDefaultRoute -and $httpsOk -and -not $scopeRequested) { 'Inconclusive' }
                          elseif (-not $hasDefaultRoute) { 'Fail' }
                          elseif (-not $hasTestableGateway -and $hasOnLinkDefaultRoute) { 'Inconclusive' }
                          elseif ($gatewayReachable) { 'Pass' }
                          elseif ($gatewayUnreachable) { 'Fail' }
                          else { 'Inconclusive' }
    $externalLayerStatus = if ($externalIpEvidence) { 'Pass' }
                           elseif ($noIpv4ButOperational -or $httpsTransportObserved) { 'Inconclusive' }
                           else { 'Fail' }
    $dnsLayerStatus = if ($dnsOk) { 'Pass' }
                      elseif ($httpsOk -or $httpsTransportObserved) { 'Inconclusive' }
                      else { 'Fail' }
    $httpsLayerStatus = if ($httpsOk) { 'Pass' }
                        elseif ($httpsTransportObserved -or $namedTcpOk) { 'Inconclusive' }
                        else { 'Fail' }

    $explicitLayerFailures = New-Object System.Collections.ArrayList
    if (-not $loopbackOk) { [void]$explicitLayerFailures.Add('LocalStack') }
    if (($upFacts.Count + $upIpv6Facts.Count) -eq 0) { [void]$explicitLayerFailures.Add('AdapterLink') }
    if ($ipv4LayerStatus -eq 'Fail') { [void]$explicitLayerFailures.Add('IPv4Dhcp') }
    if ($gatewayLayerStatus -eq 'Fail') { [void]$explicitLayerFailures.Add('GatewayLan') }
    if ($externalLayerStatus -eq 'Fail') { [void]$explicitLayerFailures.Add('ExternalIp') }
    if ($dnsLayerStatus -eq 'Fail') { [void]$explicitLayerFailures.Add('Dns') }
    if ($httpsLayerStatus -eq 'Fail') { [void]$explicitLayerFailures.Add('Tcp443Https') }
    if ($explicitLayerFailures.Count -gt 0 -and $primary -in @('Healthy','IPv6Only','GlobalConnectivityWithoutIPv4Evidence','AlternativePath','ExternalService')) {
        [void]$qualityWarnings.Add(("Hay capas explicitas en Fail ({0}); el agregado no puede ser Healthy." -f ($explicitLayerFailures -join ', ')))
    }

    $operational = ($primary -in @('Healthy', 'IPv6Only', 'GlobalConnectivityWithoutIPv4Evidence', 'AlternativePath', 'ExternalService'))
    $observedOverallState = if (-not $operational) { 'Unhealthy' }
                            elseif ($primary -in @('AlternativePath','ExternalService')) { 'Degraded' }
                            elseif ($qualityWarnings.Count -gt 0) { 'Degraded' }
                            else { 'Healthy' }
    $reportedOverallState = if ($VerificationPendingRestart) { 'VerificationPendingRestart' } else { $observedOverallState }
    $reportedPrimary = if ($VerificationPendingRestart) { 'VerificationPendingRestart' } else { $primary }

    $recommendations = New-Object System.Collections.ArrayList
    switch ($primary) {
        'LocalStack' { [void]$recommendations.Add('Revisar servicios/controladores de red; Winsock es la unica escalacion local automatizada permitida para esta clasificacion.') }
        'AdapterLink' { [void]$recommendations.Add('Verificar cable, puerto/switch, radio Wi-Fi, modo avion y estado del driver; como maximo reiniciar el adaptador elegido.') }
        'DHCP' { [void]$recommendations.Add('Renovar solo la interfaz DHCP afectada y revisar disponibilidad/alcance del servidor DHCP.') }
        'LocalIpConfiguration' { [void]$recommendations.Add('Validar la configuracion IP estatica con la documentacion de la red; no reemplazarla a ciegas.') }
        'GatewayLAN' { [void]$recommendations.Add('Validar gateway, VLAN, cable/Wi-Fi y equipo de acceso local antes de escalar al ISP.') }
        'InternetISP' { [void]$recommendations.Add('La LAN puede estar activa; revisar firewall perimetral, modem/router y estado del ISP. No corresponde reset local automatico.') }
        'DNS' { [void]$recommendations.Add('Revisar alcance de DNS y politicas VPN/corporativas; no sustituir DNS ni resetear adaptadores/pila.') }
        'HttpsProxy' { [void]$recommendations.Add('Revisar proxy, autenticacion, inspeccion TLS, firewall y hora/certificados sin borrar el proxy corporativo.') }
        'ExternalService' { [void]$recommendations.Add('El transporte HTTPS funciono y el endpoint devolvio 5xx; escalar al servicio/proveedor sin reset local automatico.') }
        'AlternativePath' { [void]$recommendations.Add('Hay conectividad por proxy/cache/ruta alternativa, pero una capa directa quedo inconclusa; revisar la aplicacion y el path real antes de reparar.') }
        'IPv6Only' { [void]$recommendations.Add('Conectividad funcional observada por IPv6; confirmar si la aplicacion afectada exige IPv4.') }
        'GlobalConnectivityWithoutIPv4Evidence' { [void]$recommendations.Add('Hay conectividad global, pero no se pudo vincular a una interfaz IPv4/IPv6 concreta; repetir con InterfaceAlias y revisar telemetria local.') }
        default { [void]$recommendations.Add('Conectividad funcional observada en las pruebas realizadas.') }
    }
    if ($qualityWarnings.Count -gt 0) {
        [void]$recommendations.Add('Correlacionar calidad con cableado/Wi-Fi, driver, congestion LAN o ISP; no cambiar MTU/offloads sin evidencia adicional.')
    }
    if ($VerificationPendingRestart) {
        [void]$recommendations.Add('La verificacion definitiva queda pendiente hasta reiniciar Windows y repetir DiagnoseOnly.')
    }

    $result = [pscustomobject][ordered]@{
        Timestamp                     = (Get-Date).ToString('o')
        Stage                         = $Stage
        OverallState                  = $reportedOverallState
        PrimaryClassification         = $reportedPrimary
        ObservedOverallState          = $observedOverallState
        ObservedPrimaryClassification = $primary
        VerificationPendingRestart    = [bool]$VerificationPendingRestart
        Scope                         = [pscustomobject][ordered]@{
            Requested                       = $scopeRequested
            InterfaceAlias                  = $(if ($scopeRequested) { $InterfaceAlias } else { $null })
            LocalLayersScoped               = $scopeRequested
            GlobalConnectivityTestsBound    = $false
            Note                            = $(if ($scopeRequested) { 'Las capas locales se acotan al alias exacto. DNS/TCP/HTTPS no pueden vincularse de forma portable en WinPS 5.1 y pueden usar otra ruta.' } else { 'Sin scope: se evalua el conjunto de interfaces y rutas activas.' })
        }
        Classifications               = @($classifications)
        Layers                        = [pscustomobject][ordered]@{
            LocalStack = [pscustomobject]@{ Status = $(if ($loopbackOk) { 'Pass' } else { 'Fail' }); Evidence = $localStackTest }
            AdapterLink = [pscustomobject]@{ Status = $(if (($upFacts.Count + $upIpv6Facts.Count) -gt 0) { 'Pass' } else { 'Fail' }); ActiveIPv4Interfaces = $upFacts.Count; ActiveIPv6Interfaces = $upIpv6Facts.Count }
            IPv4Dhcp = [pscustomobject]@{ Status = $ipv4LayerStatus; ValidInterfaces = $validFacts.Count; DhcpProblems = $dhcpProblems.Count }
            IPv6 = [pscustomobject]@{ Status = $(if ($usableIpv6Facts.Count -gt 0) { 'Pass' } else { 'Inconclusive' }); UsableInterfaces = $usableIpv6Facts.Count; Interfaces = @($ipv6Facts) }
            GatewayLan = [pscustomobject]@{ Status = $gatewayLayerStatus; HasDefaultRoute = $hasDefaultRoute; HasTestableGateway = $hasTestableGateway; HasOnLinkDefaultRoute = $hasOnLinkDefaultRoute; Evidence = @($gatewayEvidence) }
            ExternalIp = [pscustomobject]@{ Status = $externalLayerStatus; Icmp = @($icmpResults); DirectTcp443 = @($directTcpResults) }
            Dns = [pscustomobject]@{ Status = $dnsLayerStatus; GlobalScope = $true; Tests = @($dnsResults) }
            Tcp443Https = [pscustomobject]@{ Status = $httpsLayerStatus; GlobalScope = $true; ProxyAuthenticationRequired = $proxyAuthenticationRequired; ExternalServiceErrorObserved = $externalServiceErrorObserved; Tcp = @($namedTcpResults); Https = @($httpsResults) }
        }
        Interfaces                    = @($facts)
        Quality                       = [pscustomobject][ordered]@{
            State                = $(if ($qualityWarnings.Count -gt 0) { 'Degraded' } else { 'NoMeasuredDegradation' })
            Warnings             = @($qualityWarnings)
            AdapterCounterDeltas = @($counterDeltas)
            RelevantAdapters     = @($relevantAliases)
            Note                 = 'ICMP y latencia son muestras breves. Los contadores se preservan alrededor del trafico, pero sin denominador de paquetes no gobiernan por si solos el estado.'
        }
        Recommendations               = @($recommendations)
    }

    $script:DiagnosisSequence++
    $safeStage = ($Stage -replace '[^A-Za-z0-9_-]', '-')
    $diagnosisPath = Join-Path $script:SessionPath ('diagnosis-{0:D2}-{1}.json' -f $script:DiagnosisSequence, $safeStage)
    Write-JsonFile -Value $result -Path $diagnosisPath -Depth 16

    $color = if ($reportedOverallState -eq 'Healthy') { [ConsoleColor]::Green }
             elseif ($reportedOverallState -in @('Degraded', 'VerificationPendingRestart')) { [ConsoleColor]::Yellow }
             else { [ConsoleColor]::Red }
    Write-Log -Level RESULT -Color $color -Message ("Estado: {0} | Clasificacion: {1}" -f $reportedOverallState, $reportedPrimary)
    foreach ($classification in $classifications) { Write-Log -Message ("  - {0}" -f $classification) }
    foreach ($warning in $qualityWarnings) { Write-Log -Level WARN -Color Yellow -Message ("Calidad: {0}" -f $warning) }

    return $result
}

function Invoke-ConservativeRemediation {
    param(
        [Parameter(Mandatory = $true)]$Diagnosis,
        [Parameter(Mandatory = $true)][ValidateSet('Repair', 'NonInteractive')][string]$Mode
    )

    Write-Log -Level ACTION -Color Cyan -Message 'Etapa conservadora: solo acciones justificadas; no se cambia DNS, proxy, rutas, firewall ni parametros TCP.'

    if ($Diagnosis.ObservedPrimaryClassification -eq 'DNS') {
        if ($Mode -eq 'NonInteractive') {
            Add-ActionRecord -Stage 'Conservative' -Action 'FlushDnsCache' -Status 'OmittedNonInteractive' -Detail 'La limpieza DNS requiere confirmacion interactiva basada en evidencia.'
            Write-Log -Level WARN -Color Yellow -Message 'Se observo evidencia compatible con DNS, pero NonInteractive no limpia cache ni cambia configuracion.'
        }
        else {
            Write-Log -Level WARN -Color Yellow -Message 'La salida IP respondio y todos los targets DNS fallaron. Limpiar cache no cambia los servidores configurados, pero puede descartar entradas locales utiles.'
            $dnsConfirmation = Read-Host 'Escribi SI para limpiar solamente la cache DNS; Enter omite'
            if ($dnsConfirmation -ceq 'SI') {
                try {
                    if (Get-Command Clear-DnsClientCache -ErrorAction SilentlyContinue) {
                        Clear-DnsClientCache -ErrorAction Stop
                    }
                    else {
                        & (Get-SystemToolPath -Name 'ipconfig.exe') /flushdns | Out-Null
                        if ($LASTEXITCODE -ne 0) { throw "ipconfig /flushdns devolvio $LASTEXITCODE" }
                    }
                    Add-ActionRecord -Stage 'Conservative' -Action 'FlushDnsCache' -Status 'Succeeded'
                    Write-Log -Level ACTION -Color Cyan -Message 'Cache DNS local limpiada con confirmacion explicita.'
                }
                catch {
                    Add-ActionRecord -Stage 'Conservative' -Action 'FlushDnsCache' -Status 'Failed' -Detail $_.Exception.Message
                    Write-Log -Level WARN -Color Yellow -Message ("Fallo la limpieza de cache DNS: {0}" -f $_.Exception.Message)
                }
            }
            else {
                Add-ActionRecord -Stage 'Conservative' -Action 'FlushDnsCache' -Status 'Declined'
            }
        }
    }

    # El registro dinamico del nombre del host no corrige la resolucion cliente y
    # puede ser impropio en una red corporativa; por eso no forma parte de esta etapa.

    if ($Diagnosis.PrimaryClassification -eq 'GatewayLAN') {
        $removed = 0
        foreach ($gatewayTest in @($Diagnosis.Layers.GatewayLan.Evidence)) {
            if ($gatewayTest.NeighborState -notin @('Incomplete', 'Unreachable')) { continue }
            try {
                Remove-NetNeighbor -InterfaceIndex $gatewayTest.InterfaceIndex -IPAddress $gatewayTest.Gateway -Confirm:$false -ErrorAction Stop
                $removed++
                Add-ActionRecord -Stage 'Conservative' -Action 'RemoveFailedNeighbor' -Status 'Succeeded' -Detail ("{0} en ifIndex {1}" -f $gatewayTest.Gateway, $gatewayTest.InterfaceIndex)
            }
            catch {
                Add-ActionRecord -Stage 'Conservative' -Action 'RemoveFailedNeighbor' -Status 'Failed' -Detail $_.Exception.Message
            }
        }
        if ($removed -gt 0) {
            Write-Log -Level ACTION -Color Cyan -Message ("Se eliminaron {0} vecinos ARP fallidos; no se vacio la tabla completa." -f $removed)
        }
    }

    $renewCandidates = @($Diagnosis.Interfaces | Where-Object {
        $_.IsUp -and $_.DhcpEnabled -and (-not $_.HasValidIPv4 -or $_.HasApipa)
    })
    foreach ($candidate in $renewCandidates) {
        try {
            $configuration = Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter ("InterfaceIndex = {0} AND IPEnabled = TRUE AND DHCPEnabled = TRUE" -f $candidate.InterfaceIndex) -ErrorAction Stop |
                Select-Object -First 1
            if ($null -eq $configuration) { throw 'No se encontro una configuracion CIM DHCP elegible.' }
            $renewResult = Invoke-CimMethod -InputObject $configuration -MethodName RenewDHCPLease -ErrorAction Stop
            $returnValue = [int](Get-PropertyValue $renewResult 'ReturnValue' -Default -1)
            if ($returnValue -notin @(0, 1)) { throw "RenewDHCPLease devolvio codigo $returnValue" }
            if ($returnValue -eq 1) {
                $script:RequiresRestart = $true
                [void]$script:RestartReasons.Add(("RenewDHCPLease en {0} devolvio exito con reinicio requerido." -f $candidate.InterfaceAlias))
                Add-ActionRecord -Stage 'Conservative' -Action 'RenewDhcpLease' -Status 'SucceededRestartRequired' -Detail ("{0} (ifIndex {1})" -f $candidate.InterfaceAlias, $candidate.InterfaceIndex)
                Write-Log -Level WARN -Color Yellow -Message ("DHCP se renovo en {0}, pero Windows informa que hace falta reiniciar." -f $candidate.InterfaceAlias)
                break
            }
            else {
                Add-ActionRecord -Stage 'Conservative' -Action 'RenewDhcpLease' -Status 'Succeeded' -Detail ("{0} (ifIndex {1})" -f $candidate.InterfaceAlias, $candidate.InterfaceIndex)
                Write-Log -Level ACTION -Color Cyan -Message ("Concesion DHCP renovada solo en {0}." -f $candidate.InterfaceAlias)
            }
        }
        catch {
            Add-ActionRecord -Stage 'Conservative' -Action 'RenewDhcpLease' -Status 'Failed' -Detail ("{0}: {1}" -f $candidate.InterfaceAlias, $_.Exception.Message)
            Write-Log -Level WARN -Color Yellow -Message ("No se pudo renovar DHCP en {0}: {1}" -f $candidate.InterfaceAlias, $_.Exception.Message)
        }
    }

    if ($renewCandidates.Count -gt 0) { Start-Sleep -Seconds 5 }
}

function Show-RemoteSessionWarning {
    $allEvidence = @(Get-RemoteSessionEvidence)
    $detectionErrors = @($allEvidence | Where-Object { $_.Type -eq 'DetectionUnavailable' })
    if ($detectionErrors.Count -gt 0) {
        Write-Log -Level ERROR -Color Red -Message 'No se pudo completar la deteccion de sesiones remotas. Las acciones disruptivas quedan BLOQUEADAS por seguridad.'
        foreach ($entry in $detectionErrors) {
            Write-Log -Level ERROR -Color Red -Message ("  Deteccion remota: {0}" -f $entry.Detail)
        }
        return [pscustomobject]@{
            CanProceed        = $false
            DetectionSucceeded = $false
            ActiveRemoteSession = $null
            Evidence          = @($allEvidence)
        }
    }

    $remoteEvidence = @($allEvidence | Where-Object { $_.Type -ne 'DetectionUnavailable' })
    if ($remoteEvidence.Count -gt 0) {
        Write-Log -Level ERROR -Color Red -Message 'Se detectaron sesiones remotas o conexiones de administracion activas. Las acciones disruptivas quedan BLOQUEADAS.'
        foreach ($entry in $remoteEvidence) {
            Write-Log -Level WARN -Color Red -Message ("  {0}: {1}" -f $entry.Type, ($entry | ConvertTo-Json -Compress))
        }
        Write-Log -Level ERROR -Color Red -Message 'Ejecuta esta etapa localmente con una ventana de mantenimiento; esta version no ofrece override remoto.'
    }
    else {
        Write-Log -Level WARN -Color Yellow -Message 'No se detectaron sesiones remotas conocidas; esta deteccion no cubre todas las herramientas de acceso remoto.'
    }
    return [pscustomobject]@{
        CanProceed          = ($remoteEvidence.Count -eq 0)
        DetectionSucceeded  = $true
        ActiveRemoteSession = ($remoteEvidence.Count -gt 0)
        Evidence            = @($allEvidence)
    }
}

function Select-AdaptersForRestart {
    param([Parameter(Mandatory = $true)]$Diagnosis)

    $script:AdapterSelectionDeclined = $false

    $candidates = @($Diagnosis.Interfaces | Where-Object {
        $_.HardwareInterface -and $_.Status -ne 'Disabled'
    })
    if ($candidates.Count -eq 0) {
        Write-Log -Level WARN -Color Yellow -Message 'No hay adaptadores fisicos elegibles para reiniciar de forma segura.'
        return @()
    }

    Write-Host ''
    Write-Host 'Adaptadores fisicos elegibles (NO se seleccionan automaticamente):' -ForegroundColor Cyan
    for ($i = 0; $i -lt $candidates.Count; $i++) {
        Write-Host ('  [{0}] {1} | {2} | Link {3} | ifIndex {4}' -f ($i + 1),
            $candidates[$i].InterfaceAlias, $candidates[$i].Status,
            $candidates[$i].LinkSpeed, $candidates[$i].InterfaceIndex)
    }
    $answer = Read-Host 'Ingresa numeros separados por coma, o Enter para omitir'
    if ([string]::IsNullOrWhiteSpace($answer)) {
        $script:AdapterSelectionDeclined = $true
        return @()
    }
    if ($answer -notmatch '^\s*\d+(\s*,\s*\d+)*\s*$') {
        Write-Log -Level WARN -Color Yellow -Message 'Seleccion invalida; no se reinicio ningun adaptador.'
        return @()
    }

    $selected = New-Object System.Collections.ArrayList
    foreach ($numberText in ($answer -split ',')) {
        $number = [int]$numberText.Trim()
        if ($number -lt 1 -or $number -gt $candidates.Count) {
            Write-Log -Level WARN -Color Yellow -Message ("Indice fuera de rango: {0}. Se omite toda la seleccion." -f $number)
            return @()
        }
        if (-not ($selected -contains $candidates[$number - 1])) {
            [void]$selected.Add($candidates[$number - 1])
        }
    }
    return @($selected)
}

function Get-NetAdapterByInterfaceGuid {
    param([Parameter(Mandatory = $true)][string]$InterfaceGuid)
    if ([string]::IsNullOrWhiteSpace($InterfaceGuid)) { throw 'InterfaceGuid vacio.' }
    $normalizedGuid = $InterfaceGuid.Trim().Trim([char[]]'{}')
    $matches = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop | Where-Object {
        $candidateGuid = [string](Get-PropertyValue $_ 'InterfaceGuid' -Default '')
        $candidateGuid -and [string]::Equals($candidateGuid.Trim().Trim([char[]]'{}'), $normalizedGuid, [StringComparison]::OrdinalIgnoreCase)
    })
    if ($matches.Count -ne 1) {
        throw ("No se pudo identificar univocamente el adaptador por InterfaceGuid; coincidencias: {0}." -f $matches.Count)
    }
    return $matches[0]
}

function Test-NetAdapterEnabledState {
    param([Parameter(Mandatory = $true)]$Adapter)
    $status = [string](Get-PropertyValue $Adapter 'Status' -Default '')
    $adminStatus = [string](Get-PropertyValue $Adapter 'AdminStatus' -Default '')
    if ($status -in @('Disabled','Not Present')) { return $false }
    if ($adminStatus) { return ($adminStatus -eq 'Up') }
    return ($status -in @('Up','Disconnected'))
}

function Restart-SelectedAdapters {
    param([Parameter(Mandatory = $true)]$Adapters)

    $results = New-Object System.Collections.ArrayList
    foreach ($adapter in $Adapters) {
        $failureMessage = $null
        $targetGuid = [string](Get-PropertyValue $adapter 'InterfaceGuid' -Default '')
        $attempted = $false
        $recoverySafe = $false
        $finalStatus = $null
        $finalAdminStatus = $null
        try {
            Write-Log -Level ACTION -Color Magenta -Message ("Reiniciando adaptador seleccionado: {0}" -f $adapter.InterfaceAlias)
            $netAdapter = @(Get-NetAdapter -ErrorAction Stop |
                Where-Object { [int]$_.ifIndex -eq [int]$adapter.InterfaceIndex })
            if ($netAdapter.Count -ne 1) {
                throw ("Se esperaban 1 adaptador con ifIndex {0} y se encontraron {1}." -f $adapter.InterfaceIndex, $netAdapter.Count)
            }
            $targetGuid = [string](Get-PropertyValue $netAdapter[0] 'InterfaceGuid' -Default $targetGuid)
            if ([string]::IsNullOrWhiteSpace($targetGuid)) { throw 'El adaptador no expone InterfaceGuid; no se puede garantizar recuperacion segura.' }
            $attempted = $true
            Disable-NetAdapter -InputObject $netAdapter[0] -Confirm:$false -ErrorAction Stop
            Start-Sleep -Seconds 2
        }
        catch {
            $failureMessage = $_.Exception.Message
        }
        finally {
            try {
                $currentAdapter = Get-NetAdapterByInterfaceGuid -InterfaceGuid $targetGuid
                if (-not (Test-NetAdapterEnabledState -Adapter $currentAdapter)) {
                    Enable-NetAdapter -InputObject $currentAdapter -Confirm:$false -ErrorAction Stop
                }

                $enabled = $false
                for ($attempt = 1; $attempt -le 12; $attempt++) {
                    $currentAdapter = Get-NetAdapterByInterfaceGuid -InterfaceGuid $targetGuid
                    $finalStatus = [string](Get-PropertyValue $currentAdapter 'Status' -Default '')
                    $finalAdminStatus = [string](Get-PropertyValue $currentAdapter 'AdminStatus' -Default '')
                    if (Test-NetAdapterEnabledState -Adapter $currentAdapter) {
                        $enabled = $true
                        break
                    }
                    Start-Sleep -Milliseconds 750
                }
                if (-not $enabled) {
                    throw ("Postcondicion de Enable no confirmada (Status={0}; AdminStatus={1})." -f $finalStatus, $finalAdminStatus)
                }
                $recoverySafe = $true
            }
            catch {
                $enableError = $_.Exception.Message
                $failureMessage = if ($failureMessage) {
                    '{0}; ademas fallo la verificacion/recuperacion: {1}' -f $failureMessage, $enableError
                }
                else {
                    'Fallo la verificacion/recuperacion: {0}' -f $enableError
                }
                Write-Log -Level ERROR -Color Red -Message ("ATENCION: no se pudo garantizar el estado habilitado de {0}. Revisalo manualmente. Detalle: {1}" -f $adapter.InterfaceAlias, $enableError)
            }
        }

        $succeeded = (-not $failureMessage -and $recoverySafe)
        if (-not $succeeded) {
            Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status 'Failed' -Detail ("{0}: {1}" -f $adapter.InterfaceAlias, $failureMessage)
            Write-Log -Level ERROR -Color Red -Message ("Fallo el reinicio de {0}: {1}" -f $adapter.InterfaceAlias, $failureMessage)
        }
        else {
            Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status 'Succeeded' -Detail ("{0} (ifIndex {1}); Status={2}; AdminStatus={3}" -f $adapter.InterfaceAlias, $adapter.InterfaceIndex, $finalStatus, $finalAdminStatus)
        }
        [void]$results.Add([pscustomobject][ordered]@{
            InterfaceAlias = $adapter.InterfaceAlias
            InterfaceGuid  = $targetGuid
            Attempted      = $attempted
            Succeeded      = $succeeded
            RecoverySafe   = $recoverySafe
            FinalStatus    = $finalStatus
            FinalAdminStatus = $finalAdminStatus
            Error          = $failureMessage
        })
    }
    if (@($results | Where-Object { $_.Attempted }).Count -gt 0) { Start-Sleep -Seconds 8 }
    return [pscustomobject][ordered]@{
        Attempted      = @($results | Where-Object { $_.Attempted }).Count
        Succeeded      = @($results | Where-Object { $_.Succeeded }).Count
        Failed         = @($results | Where-Object { -not $_.Succeeded }).Count
        RecoveryUnsafe = @($results | Where-Object { -not $_.RecoverySafe }).Count
        Results        = @($results)
    }
}

function Get-ProtectedNetworkConfigurationEvidence {
    $evidence = New-Object System.Collections.ArrayList
    $errors = New-Object System.Collections.ArrayList

    # FAIL-CLOSED: estas consultas no usan el wrapper tolerante del diagnostico.
    # Cualquier error impide ofrecer un reset TCP-IP global.
    try {
        $ipInterfaces = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop)
        $addresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop)
        foreach ($ipInterface in $ipInterfaces) {
            $index = [int](Get-PropertyValue $ipInterface 'InterfaceIndex' -Default -1)
            $alias = [string](Get-PropertyValue $ipInterface 'InterfaceAlias' -Default '')
            if ($index -lt 0 -or $index -eq 1 -or $alias -match '(?i)Loopback|Bucle') { continue }
            if ([string](Get-PropertyValue $ipInterface 'Dhcp' -Default 'Disabled') -eq 'Enabled') { continue }

            # Se preserva cualquier direccion, aun APIPA, Duplicate, Tentative o Invalid.
            $configuredAddresses = @($addresses | Where-Object {
                [int]$_.InterfaceIndex -eq $index -and $_.IPAddress -and $_.IPAddress -notlike '127.*'
            })
            if ($configuredAddresses.Count -gt 0) {
                [void]$evidence.Add([pscustomobject][ordered]@{
                    Kind           = 'NonDhcpIpv4Configuration'
                    InterfaceAlias = $alias
                    InterfaceIndex = $index
                    Value          = @($configuredAddresses | ForEach-Object {
                        [pscustomobject]@{
                            IPAddress    = [string]$_.IPAddress
                            PrefixLength = Get-PropertyValue $_ 'PrefixLength'
                            AddressState = [string](Get-PropertyValue $_ 'AddressState' -Default 'Unknown')
                            PrefixOrigin = [string](Get-PropertyValue $_ 'PrefixOrigin' -Default 'Unknown')
                        }
                    })
                })
            }
        }
    }
    catch {
        [void]$errors.Add([pscustomobject]@{
            Query     = 'IPv4InterfacesAndAddresses'
            ErrorType = $_.Exception.GetType().FullName
            Detail    = $_.Exception.Message
        })
    }

    # NameServer (no DhcpNameServer) identifica servidores DNS configurados
    # manualmente en la interfaz. Se consulta el registro, pero nunca se modifica.
    try {
        $adapters = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop)
        foreach ($adapter in $adapters) {
            $rawGuid = Get-PropertyValue $adapter 'InterfaceGuid'
            if ($null -eq $rawGuid) { throw 'Un adaptador no expuso InterfaceGuid durante la proteccion DNS.' }
            $guidText = if ($rawGuid -is [Guid]) { $rawGuid.ToString('B') } else { [string]$rawGuid }
            if ($guidText -notmatch '^\{') { $guidText = '{' + $guidText.Trim([char[]]'{}') + '}' }
            $keyPath = 'HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\{0}' -f $guidText
            $properties = Get-ItemProperty -LiteralPath $keyPath -ErrorAction Stop
            $manualDns = [string](Get-PropertyValue $properties 'NameServer' -Default '')
            if (-not [string]::IsNullOrWhiteSpace($manualDns)) {
                [void]$evidence.Add([pscustomobject][ordered]@{
                    Kind           = 'StaticDns'
                    InterfaceAlias = [string](Get-PropertyValue $adapter 'Name' -Default '')
                    InterfaceIndex = [int](Get-PropertyValue $adapter 'ifIndex' -Default -1)
                    Value          = $manualDns
                })
            }
        }
    }
    catch {
        [void]$errors.Add([pscustomobject]@{
            Query     = 'StaticDnsRegistry'
            ErrorType = $_.Exception.GetType().FullName
            Detail    = $_.Exception.Message
        })
    }

    try {
        # Se protegen TODAS las rutas persistentes, incluso on-link (NextHop 0.0.0.0).
        $persistentRoutes = @(Get-NetRoute -AddressFamily IPv4 -PolicyStore PersistentStore -ErrorAction Stop)
        foreach ($route in $persistentRoutes) {
            [void]$evidence.Add([pscustomobject][ordered]@{
                Kind           = 'PersistentRoute'
                InterfaceAlias = [string](Get-PropertyValue $route 'InterfaceAlias' -Default '')
                InterfaceIndex = [int](Get-PropertyValue $route 'InterfaceIndex' -Default -1)
                Value          = ('{0} via {1}' -f $route.DestinationPrefix, $route.NextHop)
            })
        }
    }
    catch {
        [void]$errors.Add([pscustomobject]@{
            Query     = 'PersistentRoutes'
            ErrorType = $_.Exception.GetType().FullName
            Detail    = $_.Exception.Message
        })
    }

    return [pscustomobject][ordered]@{
        QuerySucceeded = ($errors.Count -eq 0)
        TcpResetAllowed = ($errors.Count -eq 0 -and $evidence.Count -eq 0)
        Evidence        = @($evidence)
        Errors          = @($errors)
    }
}

function Save-TcpResetBackup {
    try {
        $ipInterfaces = @(Get-NetIPInterface -AddressFamily IPv4 -ErrorAction Stop |
            Select-Object InterfaceAlias, InterfaceIndex, ConnectionState, Dhcp, InterfaceMetric, NlMtu)
        $ipAddresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction Stop |
            Select-Object InterfaceAlias, InterfaceIndex, IPAddress, PrefixLength, PrefixOrigin, SuffixOrigin, AddressState)
        $dnsServers = @(Get-DnsClientServerAddress -AddressFamily IPv4 -ErrorAction Stop |
            Select-Object InterfaceAlias, InterfaceIndex, ServerAddresses)
        $persistentRoutes = @(Get-NetRoute -AddressFamily IPv4 -PolicyStore PersistentStore -ErrorAction Stop |
            Select-Object InterfaceAlias, InterfaceIndex, DestinationPrefix, NextHop, RouteMetric, PolicyStore)
        $adapters = @(Get-NetAdapter -IncludeHidden -ErrorAction Stop |
            Select-Object Name, InterfaceDescription, ifIndex, InterfaceGuid, Status, MacAddress)

        $backup = [pscustomobject][ordered]@{
            CapturedAt       = (Get-Date).ToString('o')
            Purpose          = 'Referencia previa a reset TCP-IP; restauracion manual validada por un tecnico.'
            IpInterfaces     = @($ipInterfaces)
            IpAddresses      = @($ipAddresses)
            DnsServers       = @($dnsServers)
            PersistentRoutes = @($persistentRoutes)
            Adapters         = @($adapters)
        }
        $jsonPath = Join-Path $script:SessionPath 'tcpip-reset-backup.json'
        Write-JsonFile -Value $backup -Path $jsonPath -Depth 10

        $guide = New-Object System.Collections.Generic.List[string]
        $guide.Add('REFERENCIA DE RESTAURACION TCP-IP (NO EJECUTABLE)')
        $guide.Add('Validar cada valor con la documentacion de la red antes de restaurar.')
        $guide.Add('Los comandos permanecen comentados deliberadamente.')
        $guide.Add('')
        $guide.Add('DIRECCIONES OBSERVADAS:')
        $interfaceByIndex = @{}
        foreach ($ipInterface in $ipInterfaces) { $interfaceByIndex[[int]$ipInterface.InterfaceIndex] = $ipInterface }
        foreach ($address in $ipAddresses) {
            if ($address.IPAddress -like '127.*') { continue }
            $escapedAlias = ([string]$address.InterfaceAlias).Replace("'", "''")
            $ipInterface = $null
            if ($interfaceByIndex.ContainsKey([int]$address.InterfaceIndex)) { $ipInterface = $interfaceByIndex[[int]$address.InterfaceIndex] }
            if ($null -ne $ipInterface -and [string]$ipInterface.Dhcp -eq 'Enabled') {
                $guide.Add(("# {0}: DHCP habilitado; NO convertir la concesion observada {1} en direccion estatica." -f $escapedAlias, $address.IPAddress))
            }
            else {
                $guide.Add(("# New-NetIPAddress -InterfaceAlias '{0}' -IPAddress '{1}' -PrefixLength {2}" -f $escapedAlias, $address.IPAddress, $address.PrefixLength))
            }
        }
        $guide.Add('')
        $guide.Add('DNS OBSERVADO:')
        foreach ($dnsEntry in $dnsServers) {
            $servers = @($dnsEntry.ServerAddresses | Where-Object { $_ })
            if ($servers.Count -eq 0) { continue }
            $escapedAlias = ([string]$dnsEntry.InterfaceAlias).Replace("'", "''")
            $quotedServers = @($servers | ForEach-Object { "'{0}'" -f ([string]$_).Replace("'", "''") }) -join ', '
            $ipInterface = $null
            if ($interfaceByIndex.ContainsKey([int]$dnsEntry.InterfaceIndex)) { $ipInterface = $interfaceByIndex[[int]$dnsEntry.InterfaceIndex] }
            if ($null -ne $ipInterface -and [string]$ipInterface.Dhcp -eq 'Enabled') {
                $guide.Add(("# {0}: DNS observado @({1}); confirmar si fue entregado por DHCP antes de configurar manualmente." -f $escapedAlias, $quotedServers))
            }
            else {
                $guide.Add(("# Set-DnsClientServerAddress -InterfaceAlias '{0}' -ServerAddresses @({1})" -f $escapedAlias, $quotedServers))
            }
        }
        $guide.Add('')
        $guide.Add('RUTAS PERSISTENTES OBSERVADAS:')
        foreach ($route in $persistentRoutes) {
            $escapedAlias = ([string]$route.InterfaceAlias).Replace("'", "''")
            $guide.Add(("# New-NetRoute -InterfaceAlias '{0}' -DestinationPrefix '{1}' -NextHop '{2}' -RouteMetric {3} -PolicyStore PersistentStore" -f $escapedAlias, $route.DestinationPrefix, $route.NextHop, $route.RouteMetric))
        }
        $guidePath = Join-Path $script:SessionPath 'tcpip-restore-reference.txt'
        [IO.File]::WriteAllLines($guidePath, $guide, (New-Object Text.UTF8Encoding($false)))

        return [pscustomobject]@{
            Succeeded = $true
            JsonPath  = $jsonPath
            GuidePath = $guidePath
            ErrorType = $null
        }
    }
    catch {
        return [pscustomobject]@{
            Succeeded = $false
            JsonPath  = $null
            GuidePath = $null
            ErrorType = $_.Exception.GetType().FullName
        }
    }
}

function Invoke-StackResetInteractive {
    param([Parameter(Mandatory = $true)]$Diagnosis)

    if ($Diagnosis.ObservedPrimaryClassification -ne 'LocalStack') {
        Add-ActionRecord -Stage 'StackReset' -Action 'ResetNetworkStack' -Status 'BlockedByClassification' -Detail $Diagnosis.ObservedPrimaryClassification
        Write-Log -Level WARN -Color Yellow -Message ("Reset de pila bloqueado: la clasificacion {0} no demuestra una falla local de stack." -f $Diagnosis.ObservedPrimaryClassification)
        return [pscustomobject]@{ State = 'BlockedByClassification'; RequiresRestart = $false }
    }

    $remoteStatus = Show-RemoteSessionWarning
    if (-not $remoteStatus.CanProceed) {
        $blockedState = if ($remoteStatus.ActiveRemoteSession) { 'BlockedActiveRemoteSession' } else { 'BlockedRemoteDetection' }
        Add-ActionRecord -Stage 'StackReset' -Action 'ResetNetworkStack' -Status $blockedState
        return [pscustomobject]@{ State = $blockedState; RequiresRestart = $false }
    }

    $protection = Get-ProtectedNetworkConfigurationEvidence

    Write-Host ''
    Write-Host 'ULTIMA ETAPA: restablecimiento de pila' -ForegroundColor Red
    Write-Host 'Winsock/TCP-IP puede cortar la conectividad y requiere reiniciar Windows.' -ForegroundColor Red
    Write-Host 'No modifica proxy/firewall de forma intencional, pero TCP-IP reset es invasivo.' -ForegroundColor Yellow

    $resetTcp = [bool]$protection.TcpResetAllowed
    if (-not $protection.QuerySucceeded) {
        Write-Log -Level ERROR -Color Red -Message 'Una o mas consultas de proteccion fallaron. El reset TCP-IP queda BLOQUEADO (fail-closed).'
        foreach ($queryError in @($protection.Errors)) {
            Write-Log -Level ERROR -Color Red -Message ("  {0}: {1}" -f $queryError.Query, $queryError.ErrorType)
        }
    }
    if ($protection.Evidence.Count -gt 0) {
        Write-Log -Level WARN -Color Red -Message 'Se detecto (o no se pudo descartar) configuracion IP/DNS/rutas persistente. Para preservarla se BLOQUEA el reset TCP-IP automatico.'
        foreach ($entry in @($protection.Evidence)) {
            Write-Log -Level WARN -Color Red -Message ("  {0} | {1} | ifIndex {2}" -f $entry.Kind, $entry.InterfaceAlias, $entry.InterfaceIndex)
        }
    }
    if (-not $resetTcp) {
        Write-Host 'Solo se puede ofrecer restablecer Winsock, que no cambia IP/DNS configurados.' -ForegroundColor Yellow
    }

    if ($resetTcp) {
        $backupResult = Save-TcpResetBackup
        if (-not $backupResult.Succeeded) {
            $resetTcp = $false
            Add-ActionRecord -Stage 'StackReset' -Action 'BackupTcpIpConfiguration' -Status 'Failed' -Detail $backupResult.ErrorType
            Write-Log -Level ERROR -Color Red -Message 'No se pudo crear el backup/guia de restauracion. El reset TCP-IP queda BLOQUEADO.'
        }
        else {
            Add-ActionRecord -Stage 'StackReset' -Action 'BackupTcpIpConfiguration' -Status 'Succeeded' -Detail $backupResult.GuidePath
            Write-Log -Level ACTION -Color Cyan -Message ("Backup y referencia de restauracion: {0}" -f $backupResult.GuidePath)
            $protectionRecheck = Get-ProtectedNetworkConfigurationEvidence
            if (-not $protectionRecheck.TcpResetAllowed) {
                $resetTcp = $false
                Add-ActionRecord -Stage 'StackReset' -Action 'RecheckTcpIpProtection' -Status 'Blocked' -Detail 'La configuracion protegida cambio o una consulta fallo despues del backup.'
                Write-Log -Level ERROR -Color Red -Message 'La segunda verificacion fail-closed ya no permite TCP-IP reset. Se ofrece solamente Winsock.'
            }
        }
    }

    $prompt = if ($resetTcp) {
        'Escribi RESTABLECER para ejecutar Winsock + TCP-IP; Enter cancela'
    }
    else {
        'Escribi WINSOCK para restablecer solo Winsock; Enter cancela'
    }
    $confirmation = Read-Host $prompt
    if (($resetTcp -and $confirmation -cne 'RESTABLECER') -or
        (-not $resetTcp -and $confirmation -cne 'WINSOCK')) {
        Add-ActionRecord -Stage 'StackReset' -Action 'ResetNetworkStack' -Status 'Declined'
        return [pscustomobject]@{ State = 'Declined'; RequiresRestart = $false }
    }

    if ($resetTcp) {
        $finalProtectionCheck = Get-ProtectedNetworkConfigurationEvidence
        if (-not $finalProtectionCheck.TcpResetAllowed) {
            $resetTcp = $false
            Add-ActionRecord -Stage 'StackReset' -Action 'FinalTcpIpProtectionCheck' -Status 'Blocked' -Detail 'La comprobacion inmediatamente anterior al reset no fue segura.'
            Write-Log -Level ERROR -Color Red -Message 'La comprobacion final fail-closed bloqueo TCP-IP reset. La confirmacion previa autoriza solamente Winsock en esta ejecucion.'
        }
    }

    $netsh = Get-SystemToolPath -Name 'netsh.exe'
    $winsockOutput = Join-Path $script:SessionPath 'netsh-winsock-reset.txt'
    try {
        & $netsh winsock reset 2>&1 | Out-File -LiteralPath $winsockOutput -Encoding UTF8
        if ($LASTEXITCODE -ne 0) { throw "netsh winsock reset devolvio $LASTEXITCODE" }
        Add-ActionRecord -Stage 'StackReset' -Action 'WinsockReset' -Status 'Succeeded'
        $script:RequiresRestart = $true
        [void]$script:RestartReasons.Add('Restablecimiento de Winsock ejecutado.')
    }
    catch {
        Add-ActionRecord -Stage 'StackReset' -Action 'WinsockReset' -Status 'Failed' -Detail $_.Exception.Message
        Write-Log -Level ERROR -Color Red -Message ("Fallo Winsock reset: {0}" -f $_.Exception.Message)
    }

    if ($resetTcp) {
        $tcpOutput = Join-Path $script:SessionPath 'netsh-tcpip-reset.txt'
        $tcpResetLog = Join-Path $script:SessionPath 'netsh-tcpip-reset-detail.txt'
        try {
            & $netsh int ip reset $tcpResetLog 2>&1 | Out-File -LiteralPath $tcpOutput -Encoding UTF8
            if ($LASTEXITCODE -ne 0) { throw "netsh int ip reset devolvio $LASTEXITCODE" }
            Add-ActionRecord -Stage 'StackReset' -Action 'TcpIpReset' -Status 'Succeeded'
            $script:RequiresRestart = $true
            [void]$script:RestartReasons.Add('Restablecimiento TCP-IP ejecutado.')
        }
        catch {
            Add-ActionRecord -Stage 'StackReset' -Action 'TcpIpReset' -Status 'Failed' -Detail $_.Exception.Message
            Write-Log -Level ERROR -Color Red -Message ("Fallo TCP-IP reset: {0}" -f $_.Exception.Message)
        }
    }

    if ($script:RequiresRestart) {
        Write-Log -Level ACTION -Color Magenta -Message 'El restablecimiento fue solicitado. Reinicia Windows para completar la etapa.'
    }
    if ($script:RequiresRestart) {
        return [pscustomobject]@{ State = 'SucceededPendingRestart'; RequiresRestart = $true }
    }
    return [pscustomobject]@{ State = 'AttemptedFailed'; RequiresRestart = $false }
}

function Write-FinalSummary {
    param(
        [Parameter(Mandatory = $true)][string]$Mode,
        [Parameter(Mandatory = $true)]$InitialDiagnosis,
        [Parameter(Mandatory = $true)]$FinalDiagnosis,
        [Parameter(Mandatory = $true)][int]$ExitCode,
        [string]$Note = ''
    )

    $summary = [pscustomobject][ordered]@{
        SchemaVersion     = 2
        SessionPath       = $script:SessionPath
        Mode              = $Mode
        StartedAt         = $script:StartedAt.ToString('o')
        CompletedAt       = (Get-Date).ToString('o')
        ExitCode          = $ExitCode
        RequiresRestart   = $script:RequiresRestart
        RestartReasons    = @($script:RestartReasons)
        Scope             = $FinalDiagnosis.Scope
        InitialState      = $InitialDiagnosis.OverallState
        InitialClassification = $InitialDiagnosis.PrimaryClassification
        FinalState        = $FinalDiagnosis.OverallState
        FinalClassification = $FinalDiagnosis.PrimaryClassification
        FinalObservedState = $FinalDiagnosis.ObservedOverallState
        FinalObservedClassification = $FinalDiagnosis.ObservedPrimaryClassification
        VerificationPendingRestart = $FinalDiagnosis.VerificationPendingRestart
        QualityWarnings   = @($FinalDiagnosis.Quality.Warnings)
        Recommendations   = @($FinalDiagnosis.Recommendations)
        Actions           = @($script:Actions)
        Note              = $Note
    }
    Write-JsonFile -Value $summary -Path (Join-Path $script:SessionPath 'summary.json') -Depth 12

    $lines = New-Object System.Collections.Generic.List[string]
    $lines.Add('REPORTE FINAL DE RED')
    $lines.Add(('Sesion: {0}' -f $script:SessionPath))
    $lines.Add(('Modo: {0}' -f $Mode))
    $lines.Add(('Estado inicial: {0} ({1})' -f $InitialDiagnosis.OverallState, $InitialDiagnosis.PrimaryClassification))
    $lines.Add(('Estado final: {0} ({1})' -f $FinalDiagnosis.OverallState, $FinalDiagnosis.PrimaryClassification))
    if ($FinalDiagnosis.VerificationPendingRestart) {
        $lines.Add(('Medicion previa al reinicio: {0} ({1}); no es verificacion final.' -f $FinalDiagnosis.ObservedOverallState, $FinalDiagnosis.ObservedPrimaryClassification))
    }
    if ($FinalDiagnosis.Scope.Requested) {
        $lines.Add(('Scope local: {0}' -f $FinalDiagnosis.Scope.InterfaceAlias))
        $lines.Add('Advertencia de scope: DNS/TCP/HTTPS son globales y pueden usar otra interfaz.')
    }
    $lines.Add(('Reinicio requerido: {0}' -f $script:RequiresRestart))
    foreach ($reason in $script:RestartReasons) { $lines.Add(('  - {0}' -f $reason)) }
    $lines.Add(('Codigo de salida: {0}' -f $ExitCode))
    if ($Note) { $lines.Add(('Nota: {0}' -f $Note)) }
    $lines.Add('Acciones:')
    foreach ($action in $script:Actions) {
        $lines.Add(('  - [{0}] {1}: {2} {3}' -f $action.Stage, $action.Action, $action.Status, $action.Detail))
    }
    $lines.Add('Recomendaciones:')
    foreach ($recommendation in $FinalDiagnosis.Recommendations) { $lines.Add(('  - {0}' -f $recommendation)) }
    [IO.File]::WriteAllLines((Join-Path $script:SessionPath 'summary.txt'), $lines, (New-Object Text.UTF8Encoding($false)))

    Write-Host ''
    Write-Log -Level RESULT -Color Cyan -Message ("Resumen: {0}" -f (Join-Path $script:SessionPath 'summary.txt'))
    Write-Log -Level RESULT -Color Cyan -Message ("JSON:    {0}" -f (Join-Path $script:SessionPath 'summary.json'))
}

function Get-ExitCodeForDiagnosis {
    param([Parameter(Mandatory = $true)]$Diagnosis)
    if ($Diagnosis.OverallState -eq 'Healthy') { return 0 }
    if ($Diagnosis.OverallState -eq 'Degraded') { return 10 }
    return 20
}

function New-PendingRestartDiagnosis {
    param(
        [Parameter(Mandatory = $true)]$Diagnosis,
        [Parameter(Mandatory = $true)][string]$Stage
    )
    $pending = $Diagnosis | Select-Object *
    $pending.Timestamp = (Get-Date).ToString('o')
    $pending.Stage = $Stage
    $pending.OverallState = 'VerificationPendingRestart'
    $pending.PrimaryClassification = 'VerificationPendingRestart'
    $pending.VerificationPendingRestart = $true
    $pending.Classifications = @($Diagnosis.Classifications) + @('Windows informo reinicio requerido; no se ejecuta otra prueba que pueda ocultar este outcome.')
    $pending.Recommendations = @($Diagnosis.Recommendations) + @('Reinicie Windows y repita DiagnoseOnly para verificar la postcondicion.')
    return $pending
}

function Test-RemediationIsEligible {
    param(
        [Parameter(Mandatory = $true)]$Diagnosis,
        [Parameter(Mandatory = $true)][ValidateSet('Repair', 'NonInteractive')][string]$Mode
    )

    $classification = $Diagnosis.ObservedPrimaryClassification
    if ($Mode -eq 'Repair') {
        return ($classification -in @('LocalStack', 'AdapterLink', 'DHCP', 'LocalIpConfiguration', 'GatewayLAN', 'DNS'))
    }

    if ($classification -eq 'DHCP') {
        return (@($Diagnosis.Interfaces | Where-Object {
            $_.IsUp -and $_.DhcpEnabled -and (-not $_.HasValidIPv4 -or $_.HasApipa)
        }).Count -gt 0)
    }
    if ($classification -eq 'GatewayLAN') {
        return (@($Diagnosis.Layers.GatewayLan.Evidence | Where-Object {
            $_.NeighborState -in @('Incomplete', 'Unreachable')
        }).Count -gt 0)
    }
    return $false
}

$modeCount = [int]$DiagnoseOnly.IsPresent + [int]$Repair.IsPresent + [int]$NonInteractive.IsPresent
if ($modeCount -gt 1) {
    [Console]::Error.WriteLine('Usa un solo modo: -DiagnoseOnly, -Repair o -NonInteractive.')
    exit 30
}
if ($modeCount -eq 0) { $DiagnoseOnly = $true }
$mode = if ($Repair) { 'Repair' } elseif ($NonInteractive) { 'NonInteractive' } else { 'DiagnoseOnly' }

$initialDiagnosis = $null
$finalDiagnosis = $null
try {
    $IcmpSamples = ConvertTo-ValidatedInteger -Value $IcmpSamples -Name 'IcmpSamples' -Minimum 2 -Maximum 10
    $TcpTimeoutMs = ConvertTo-ValidatedInteger -Value $TcpTimeoutMs -Name 'TcpTimeoutMs' -Minimum 500 -Maximum 15000
    $script:SessionPath = New-NetworkSessionDirectory
    $script:LogFile = Join-Path $script:SessionPath 'session.log'
    Write-Log -Color Cyan -Message ("TecnicoPc - diagnostico profesional de red | Modo: {0}" -f $mode)
    Write-Log -Message ("Evidencia de esta ejecucion: {0}" -f $script:SessionPath)
    Assert-TestTargets
    [void](Save-InitialSnapshot)

    $initialDiagnosis = Invoke-NetworkDiagnosis -Stage 'initial'
    $finalDiagnosis = $initialDiagnosis

    if ($mode -eq 'DiagnoseOnly') {
        $exitCode = Get-ExitCodeForDiagnosis -Diagnosis $finalDiagnosis
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode $exitCode -Note 'Modo diagnostico: no se modifico la configuracion.'
        exit $exitCode
    }

    if ($initialDiagnosis.OverallState -in @('Healthy', 'Degraded')) {
        $exitCode = Get-ExitCodeForDiagnosis -Diagnosis $initialDiagnosis
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $initialDiagnosis -ExitCode $exitCode -Note 'No se aplicaron reparaciones porque la conectividad resulto operativa.'
        exit $exitCode
    }

    if ($mode -eq 'NonInteractive' -and $initialDiagnosis.ObservedPrimaryClassification -eq 'DNS') {
        Add-ActionRecord -Stage 'Conservative' -Action 'FlushDnsCache' -Status 'OmittedNonInteractive' -Detail 'La limpieza DNS requiere confirmacion interactiva basada en evidencia.'
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'NonInteractive omitio deliberadamente la limpieza de cache DNS; revisar DNS/VPN/politica con la evidencia generada.'
        exit 20
    }

    if (-not (Test-RemediationIsEligible -Diagnosis $initialDiagnosis -Mode $mode)) {
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'La clasificacion no habilita una remediacion local segura en este modo; se conserva evidencia para escalar al equipo correspondiente.'
        exit 20
    }

    if (-not (Test-IsAdministrator)) {
        Write-Log -Level ERROR -Color Red -Message 'La reparacion necesita una consola elevada. Ejecuta el BAT como administrador.'
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 21 -Note 'Diagnostico completo; reparacion no iniciada por falta de elevacion.'
        exit 21
    }

    Invoke-ConservativeRemediation -Diagnosis $initialDiagnosis -Mode $mode
    if ($script:RequiresRestart) {
        $finalDiagnosis = New-PendingRestartDiagnosis -Diagnosis $initialDiagnosis -Stage 'after-conservative-pending-restart'
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 23 -Note 'DHCP informo exito con reinicio requerido; no se ejecutaron escalaciones adicionales. La verificacion definitiva queda pendiente.'
        exit 23
    }
    $finalDiagnosis = Invoke-NetworkDiagnosis -Stage 'after-conservative'
    if ($finalDiagnosis.OverallState -in @('Healthy', 'Degraded')) {
        $exitCode = Get-ExitCodeForDiagnosis -Diagnosis $finalDiagnosis
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode $exitCode -Note 'Se observo conectividad operativa despues de la etapa conservadora; la secuencia temporal no demuestra causalidad.'
        exit $exitCode
    }

    if ($mode -eq 'NonInteractive') {
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'Persisten fallas; el modo no interactivo no ejecuta acciones disruptivas.'
        exit 20
    }

    $adapterRestartAllowlist = @('AdapterLink', 'DHCP', 'LocalIpConfiguration', 'GatewayLAN')
    $initialClassification = $initialDiagnosis.ObservedPrimaryClassification
    $currentClassification = $finalDiagnosis.ObservedPrimaryClassification
    $adapterRestartDeclined = $false
    $adapterRestartAttempted = $false

    if ($adapterRestartAllowlist -contains $currentClassification) {
        $remoteStatus = Show-RemoteSessionWarning
        if (-not $remoteStatus.CanProceed) {
            $blockedStatus = if ($remoteStatus.ActiveRemoteSession) { 'BlockedActiveRemoteSession' } else { 'BlockedRemoteDetection' }
            Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status $blockedStatus
            Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'Persisten fallas; una sesion remota activa o una deteccion incompleta bloqueo acciones disruptivas.'
            exit 20
        }

        Write-Log -Level WARN -Color Yellow -Message 'SIGUIENTE ETAPA (opcional): reiniciar solamente adaptadores fisicos elegidos. La red se cortara temporalmente.'
        $selectedAdapters = @(Select-AdaptersForRestart -Diagnosis $finalDiagnosis)
        if ($selectedAdapters.Count -gt 0) {
            $confirmation = Read-Host 'Escribi SI para reiniciar los adaptadores seleccionados'
            if ($confirmation -ceq 'SI') {
                $adapterRestartAttempted = $true
                $adapterRestartOutcome = Restart-SelectedAdapters -Adapters $selectedAdapters
                if ($adapterRestartOutcome.Failed -gt 0 -or $adapterRestartOutcome.RecoveryUnsafe -gt 0) {
                    Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'Uno o mas reinicios de adaptador fallaron o no confirmaron la postcondicion habilitada. Otra interfaz no puede convertir este resultado en exito.'
                    exit 20
                }
                $finalDiagnosis = Invoke-NetworkDiagnosis -Stage 'after-adapter-restart'
                if ($finalDiagnosis.OverallState -in @('Healthy', 'Degraded')) {
                    $exitCode = Get-ExitCodeForDiagnosis -Diagnosis $finalDiagnosis
                    Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode $exitCode -Note 'Se observo conectividad operativa despues del reinicio selectivo; la secuencia temporal no demuestra causalidad.'
                    exit $exitCode
                }
            }
            else {
                $adapterRestartDeclined = $true
                Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status 'Declined'
            }
        }
        else {
            if ($script:AdapterSelectionDeclined) {
                $adapterRestartDeclined = $true
                Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status 'Declined'
            }
            else {
                Add-ActionRecord -Stage 'AdapterRestart' -Action 'RestartAdapter' -Status 'OmittedNoEligibleAdapter'
            }
        }
    }

    # Escalacion por causa: stack reset solo si el diagnostico INICIAL y el actual
    # observaron LocalStack. AdapterLink nunca escala mas alla del reinicio selectivo.
    $stackAllowed = ($initialClassification -eq 'LocalStack' -and
        $finalDiagnosis.ObservedPrimaryClassification -eq 'LocalStack')
    if (-not $stackAllowed) {
        $exitCode = if ($adapterRestartDeclined) { 22 } else { 20 }
        $note = if ($adapterRestartDeclined) {
            'Persisten fallas y se omitio el unico paso disruptivo permitido para esta clasificacion; no corresponde reset de pila.'
        }
        elseif ($adapterRestartAttempted) {
            'Persisten fallas despues del reinicio selectivo; la clasificacion no habilita reset de pila.'
        }
        else {
            'La clasificacion apunta fuera de una falla local reparable; no se ejecutan resets de adaptador ni pila.'
        }
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode $exitCode -Note $note
        exit $exitCode
    }

    $stackResetResult = Invoke-StackResetInteractive -Diagnosis $finalDiagnosis
    if ($stackResetResult.State -eq 'SucceededPendingRestart') {
        $finalDiagnosis = New-PendingRestartDiagnosis -Diagnosis $finalDiagnosis -Stage 'after-stack-reset-pending-reboot'
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 23 -Note 'Reinicia Windows y vuelve a ejecutar -DiagnoseOnly para validar el resultado final.'
        exit 23
    }

    if ($stackResetResult.State -eq 'AttemptedFailed') {
        try { $finalDiagnosis = Invoke-NetworkDiagnosis -Stage 'after-stack-reset-failed' }
        catch { Write-Log -Level WARN -Color Yellow -Message ("No se pudo repetir el diagnostico tras el reset fallido: {0}" -f (Get-SanitizedErrorText $_.Exception.Message)) }
        Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode 20 -Note 'La etapa de reset fue intentada y fallo; una ruta alternativa posterior no convierte la reparacion en exito.'
        exit 20
    }

    $terminalCode = if ($stackResetResult.State -eq 'Declined') { 22 } else { 20 }
    $terminalNote = if ($terminalCode -eq 22) {
        'Persisten fallas y el usuario omitio la accion disruptiva permitida.'
    }
    else {
        'Persisten fallas y la accion disruptiva quedo bloqueada por seguridad o clasificacion.'
    }
    Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $finalDiagnosis -ExitCode $terminalCode -Note $terminalNote
    exit $terminalCode
}
catch {
    $failureRecord = $_
    $message = Get-SanitizedErrorText -Message $failureRecord.Exception.Message
    if ($script:RequiresRestart -and $null -ne $initialDiagnosis) {
        try {
            $pendingBase = if ($null -ne $finalDiagnosis) { $finalDiagnosis } else { $initialDiagnosis }
            $pendingDiagnosis = New-PendingRestartDiagnosis -Diagnosis $pendingBase -Stage 'exception-after-restart-required'
            Write-Log -Level WARN -Color Yellow -Message ("Una verificacion posterior fallo, pero se preserva el reinicio requerido: {0}" -f $message)
            Write-FinalSummary -Mode $mode -InitialDiagnosis $initialDiagnosis -FinalDiagnosis $pendingDiagnosis -ExitCode 23 -Note 'Una accion ya informo reinicio requerido. La verificacion posterior fallo y queda pendiente para la proxima sesion.'
            exit 23
        }
        catch { }
    }
    if ($script:LogFile) { Write-Log -Level ERROR -Color Red -Message ("Error interno: {0}" -f $message) }
    else { [Console]::Error.WriteLine($message) }

    if ($script:SessionPath) {
        $failure = [pscustomobject][ordered]@{
            Timestamp = (Get-Date).ToString('o')
            ExitCode = 30
            ErrorType = $failureRecord.Exception.GetType().FullName
            Error = $message
            ScriptStackTrace = $failureRecord.ScriptStackTrace
            Actions = @($script:Actions)
        }
        try { Write-JsonFile -Value $failure -Path (Join-Path $script:SessionPath 'failure.json') -Depth 8 } catch { }
    }
    exit 30
}
