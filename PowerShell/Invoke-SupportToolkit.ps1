#requires -Version 5.1

[CmdletBinding()]
param(
    [Parameter(Mandatory = $true)][string]$Action,
    [switch]$Force,
    [switch]$NonInteractive,
    [switch]$Elevated,
    [string]$LogRoot,
    [switch]$PrepareOnly,
    [ValidateSet('WSL2', 'HyperV')][string]$DockerBackend = 'WSL2'
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$commonPath = Join-Path $PSScriptRoot 'SupportToolkit.Common.ps1'
if (-not (Test-Path -LiteralPath $commonPath -PathType Leaf)) {
    Write-Host "[ERROR] Falta el modulo comun: $commonPath" -ForegroundColor Red
    exit 2
}
. $commonPath

$exitCodes = Get-SupportToolkitExitCodes
$validActions = @(
    'SystemInfo', 'HealthReport', 'DiskCheckReadOnly', 'SfcVerify', 'DismScan',
    'SfcRepair', 'DismRestoreHealth', 'WindowsUpdateRepair', 'DefenderScan',
    'TempCleanSafe', 'StartupDiagnostics', 'EventLogExport',
    'DiskRepairScheduled', 'RamTest', 'FullSafeRepair',
    'DockerCheck', 'DockerSetup'
)

if ($validActions -notcontains $Action) {
    Write-Host ("[ERROR] Accion no valida: {0}. Valores: {1}" -f $Action, ($validActions -join ', ')) -ForegroundColor Red
    exit $exitCodes.InvalidRequest
}

try {
    # No se confia en SystemRoot/SystemDrive heredados: las rutas privilegiadas
    # se obtienen desde las APIs de Windows antes de decidir una elevacion.
    $script:ToolkitWindowsDirectory = Get-SupportToolkitWindowsDirectory
    $script:ToolkitSystemDirectory = Get-SupportToolkitSystemDirectory
    $script:ToolkitSystemVolume = Get-SupportToolkitSystemVolume
}
catch {
    Write-Host ("[ERROR] No se pudieron resolver rutas canonicas de Windows: {0}" -f $_.Exception.Message) -ForegroundColor Red
    exit $exitCodes.InvalidRequest
}

$adminActions = @(
    'DiskCheckReadOnly', 'SfcVerify', 'DismScan', 'SfcRepair', 'DismRestoreHealth',
    'WindowsUpdateRepair', 'DefenderScan', 'EventLogExport',
    'DiskRepairScheduled', 'FullSafeRepair', 'DockerSetup'
)

if (($adminActions -contains $Action) -and -not (Test-SupportToolkitAdministrator)) {
    if ($Elevated -or $NonInteractive) {
        Write-Host '[ERROR] La accion requiere privilegios de administrador.' -ForegroundColor Red
        exit $exitCodes.ElevationRequired
    }

    Write-Host '[INFO] Se solicitara elevacion mediante UAC.' -ForegroundColor Cyan
    $elevationCode = Invoke-SupportToolkitElevation -ScriptPath $PSCommandPath -Action $Action -Force:$Force -NonInteractive:$NonInteractive -LogRoot $LogRoot -PrepareOnly:$PrepareOnly -DockerBackend $DockerBackend
    exit $elevationCode
}

function Add-PowerShellStep {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][scriptblock]$ScriptBlock,
        [string]$ArtifactName,
        [switch]$AsArray
    )

    $watch = [Diagnostics.Stopwatch]::StartNew()
    try {
        if ($AsArray) {
            $result = @(& $ScriptBlock)
        }
        else {
            $result = & $ScriptBlock
        }
        $artifactPath = $null
        if ($ArtifactName) {
            $artifactPath = Export-SupportToolkitJson -Session $Session -Name $ArtifactName -InputObject $result -Depth 8
        }
        $watch.Stop()
        Write-SupportToolkitMessage -Session $Session -Level OK -Message ("{0} completado." -f $Name)
        $step = Add-SupportToolkitStepResult -Session $Session -Name $Name -Status Success -Message 'Operacion PowerShell completada.' -DurationSeconds $watch.Elapsed.TotalSeconds -Details @{ ArtifactPath = $artifactPath }
        return [pscustomobject]@{ Succeeded = $true; Data = $result; Step = $step; ArtifactPath = $artifactPath }
    }
    catch {
        $watch.Stop()
        $errorPath = New-SupportToolkitArtifactPath -Session $Session -Name ($Name + '-error') -Extension 'txt'
        $_ | Out-String | Set-Content -LiteralPath $errorPath -Encoding UTF8
        Write-SupportToolkitMessage -Session $Session -Level ERROR -Message ("{0} fallo: {1}" -f $Name, $_.Exception.Message)
        $step = Add-SupportToolkitStepResult -Session $Session -Name $Name -Status Failed -ExitCode 1 -Message $_.Exception.Message -StdErrPath $errorPath -DurationSeconds $watch.Elapsed.TotalSeconds
        return [pscustomobject]@{ Succeeded = $false; Data = $null; Step = $step; ArtifactPath = $null }
    }
}

function Get-ActionAggregateCode {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][object[]]$Results,
        [switch]$AllowPartial
    )

    $failed = @($Results | Where-Object { -not $_ -or $_.Status -eq 'Failed' })
    if ($failed.Count -gt 0) {
        if (@($failed | Where-Object { Test-SupportToolkitMissingExecutable -Step $_ }).Count -gt 0) {
            return $exitCodes.InvalidRequest
        }
        if ($AllowPartial -and $failed.Count -lt $Results.Count) { return $exitCodes.PartialSuccess }
        return $exitCodes.Failure
    }
    if (@($Results | Where-Object { $_.Status -eq 'Cancelled' -or $_.ExitCode -eq $exitCodes.Cancelled }).Count -gt 0) {
        return $exitCodes.Cancelled
    }
    if (@($Results | Where-Object { $_.ExitCode -eq $exitCodes.RebootRequired }).Count -gt 0) {
        return $exitCodes.RebootRequired
    }
    if (@($Results | Where-Object { $_.Status -in @('Warning', 'Skipped') }).Count -gt 0) {
        return $exitCodes.PartialSuccess
    }
    return $exitCodes.Success
}

function Test-SupportToolkitMissingExecutable {
    param($Step)
    return ($Step -and $Step.ExitCode -eq $exitCodes.InvalidRequest -and [string]::IsNullOrWhiteSpace([string]$Step.Command))
}

function Invoke-SystemInfoAction {
    param($Session)

    Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Recolectando inventario mediante CIM (sin WMIC).'
    $sections = [ordered]@{}
    $failures = 0
    $collectors = [ordered]@{
        OperatingSystem = { Get-CimInstance -ClassName Win32_OperatingSystem | Select-Object Caption, Version, BuildNumber, OSArchitecture, InstallDate, LastBootUpTime, LocalDateTime }
        ComputerSystem  = { Get-CimInstance -ClassName Win32_ComputerSystem | Select-Object Manufacturer, Model, Domain, TotalPhysicalMemory }
        Bios            = { Get-CimInstance -ClassName Win32_BIOS | Select-Object Manufacturer, SMBIOSBIOSVersion, SerialNumber, ReleaseDate }
        Processor       = { Get-CimInstance -ClassName Win32_Processor | Select-Object Name, Manufacturer, NumberOfCores, NumberOfLogicalProcessors, MaxClockSpeed }
        Memory          = { Get-CimInstance -ClassName Win32_PhysicalMemory | Select-Object Manufacturer, PartNumber, Capacity, Speed, ConfiguredClockSpeed }
        PhysicalDisks   = { Get-CimInstance -ClassName Win32_DiskDrive | Select-Object Model, InterfaceType, MediaType, Size, Status, SerialNumber }
        Volumes         = { Get-CimInstance -ClassName Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID, VolumeName, FileSystem, Size, FreeSpace }
        Network         = { Get-CimInstance -ClassName Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' | Select-Object Description, MACAddress, IPAddress, IPSubnet, DefaultIPGateway, DNSServerSearchOrder, DHCPEnabled, DHCPServer }
        Hotfixes        = { Get-CimInstance -ClassName Win32_QuickFixEngineering | Sort-Object InstalledOn -Descending | Select-Object -First 50 HotFixID, Description, InstalledOn }
    }

    $arraySections = @('Processor','Memory','PhysicalDisks','Volumes','Network','Hotfixes')
    foreach ($entry in $collectors.GetEnumerator()) {
        $result = Add-PowerShellStep -Session $Session -Name ("Inventario: {0}" -f $entry.Key) -ScriptBlock $entry.Value -AsArray:($arraySections -contains $entry.Key)
        if ($result.Succeeded) { $sections[$entry.Key] = $result.Data } else { $failures++ }
    }
    $path = Export-SupportToolkitJson -Session $Session -Name 'system-info' -InputObject $sections -Depth 8
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Inventario consolidado: {0}" -f $path)
    if ($failures -gt 0) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Test-PendingReboot {
    $reasons = New-Object Collections.Generic.List[string]
    if (Test-Path 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons.Add('CBS RebootPending') }
    if (Test-Path 'Registry::HKEY_LOCAL_MACHINE\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons.Add('Windows Update RebootRequired') }
    $sessionManager = Get-ItemProperty 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
    if ($null -ne $sessionManager -and $sessionManager.PendingFileRenameOperations) { $reasons.Add('PendingFileRenameOperations') }
    return [pscustomobject]@{ Pending = ($reasons.Count -gt 0); Reasons = $reasons.ToArray() }
}

function Get-SupportEventSnapshot {
    param([string]$LogName, [datetime]$Since)
    try {
        $events = @(Get-WinEvent -FilterHashtable @{ LogName=$LogName; Level=1,2; StartTime=$Since } -MaxEvents 200 -ErrorAction Stop |
            Select-Object TimeCreated, Id, LevelDisplayName, ProviderName, Message)
        return [pscustomobject]@{ ReadSucceeded = $true; EventCount = $events.Count; Events = $events; ErrorId = $null; ErrorMessage = $null }
    }
    catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') {
            return [pscustomobject]@{ ReadSucceeded = $true; EventCount = 0; Events = @(); ErrorId = $null; ErrorMessage = $null }
        }
        return [pscustomobject]@{ ReadSucceeded = $false; EventCount = $null; Events = @(); ErrorId = $_.FullyQualifiedErrorId; ErrorMessage = $_.Exception.Message }
    }
}

function Invoke-HealthReportAction {
    param($Session)

    $since = (Get-Date).AddDays(-7)
    $collectors = [ordered]@{
        Overview = {
            $os = Get-CimInstance Win32_OperatingSystem
            [pscustomobject]@{ Uptime = ((Get-Date) - $os.LastBootUpTime).ToString(); PendingReboot = Test-PendingReboot }
        }
        Volumes = { Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | Select-Object DeviceID, VolumeName, FileSystem, Size, FreeSpace, @{n='FreePercent';e={ if ($_.Size) { [Math]::Round(($_.FreeSpace / $_.Size) * 100, 2) } }} }
        CriticalServices = {
            foreach ($serviceName in @('wuauserv','bits','cryptsvc','WinDefend','EventLog')) {
                try {
                    $service = Get-Service -Name $serviceName -ErrorAction Stop
                    [pscustomobject]@{
                        Name           = $serviceName
                        DisplayName    = $service.DisplayName
                        Status         = $service.Status.ToString()
                        StartType      = $service.StartType.ToString()
                        QuerySucceeded = $true
                        ErrorMessage   = $null
                    }
                }
                catch {
                    [pscustomobject]@{
                        Name           = $serviceName
                        DisplayName    = $null
                        Status         = $null
                        StartType      = $null
                        QuerySucceeded = $false
                        ErrorMessage   = $_.Exception.Message
                    }
                }
            }
        }
        SystemEvents = { Get-SupportEventSnapshot -LogName System -Since $since }
        ApplicationEvents = { Get-SupportEventSnapshot -LogName Application -Since $since }
    }
    $report = [ordered]@{ GeneratedAt = Get-Date; WindowStart = $since }
    $failures = 0
    $arraySections = @('Volumes','CriticalServices')
    foreach ($entry in $collectors.GetEnumerator()) {
        $result = Add-PowerShellStep -Session $Session -Name ("Salud: {0}" -f $entry.Key) -ScriptBlock $entry.Value -AsArray:($arraySections -contains $entry.Key)
        if ($result.Succeeded) {
            $report[$entry.Key] = $result.Data
            if ($entry.Key -in @('SystemEvents','ApplicationEvents')) {
                if (-not $result.Data.ReadSucceeded) {
                    $failures++
                    $result.Step.Status = 'Failed'
                    $result.Step.ExitCode = 1
                    $result.Step.Message = ("No se pudo leer el log: {0}" -f $result.Data.ErrorMessage)
                }
                else {
                    $result.Step.Message = ("Lectura correcta; eventos coincidentes: {0}." -f $result.Data.EventCount)
                }
                Save-SupportToolkitManifest -Session $Session
            }
            elseif ($entry.Key -eq 'CriticalServices') {
                $unavailableServices = @($result.Data | Where-Object { -not $_.QuerySucceeded })
                if ($unavailableServices.Count -gt 0) {
                    $failures++
                    $result.Step.Status = 'Warning'
                    $result.Step.ExitCode = $exitCodes.PartialSuccess
                    $result.Step.Message = ("No se pudieron consultar {0} servicio(s) critico(s); no se asume que esten sanos o presentes." -f $unavailableServices.Count)
                    $result.Step.Details['UnavailableServices'] = @($unavailableServices.Name)
                    Save-SupportToolkitManifest -Session $Session
                }
            }
        }
        else { $failures++ }
    }
    $path = Export-SupportToolkitJson -Session $Session -Name 'health-report' -InputObject $report -Depth 8
    Add-SupportToolkitRecommendation -Session $Session -Message 'Correlacione eventos repetidos con el horario exacto del incidente; un evento aislado no demuestra causa raiz.'
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Informe de salud: {0}" -f $path)
    if ($failures) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Invoke-DiskCheckReadOnlyAction {
    param($Session)

    $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'CHKDSK solo lectura' -FilePath (Join-Path $script:ToolkitSystemDirectory 'chkdsk.exe') -ArgumentList @($script:ToolkitSystemVolume) -SuccessExitCodes @(0, 1, 2)
    return Set-SupportToolkitChkdskOutcome -Session $Session -Step $step
}

function Set-SupportToolkitChkdskOutcome {
    param($Session, $Step)
    if ($null -eq $Step.Details -or -not ($Step.Details -is [Collections.IDictionary])) { $Step.Details = @{} }
    if (Test-SupportToolkitMissingExecutable $Step) {
        $Step.Details['Outcome'] = 'Failed'; $Step.Details['ExitMeaning'] = 'ExecutableMissing'
        Save-SupportToolkitManifest -Session $Session
        return $exitCodes.InvalidRequest
    }
    switch ([int]$Step.ExitCode) {
        0 {
            $Step.Status = 'Success'; $Step.Message = 'CHKDSK no encontro errores.'
            $Step.Details['Outcome'] = 'Clean'; $Step.Details['ExitMeaning'] = 'NoErrorsFound'
            $code = $exitCodes.Success
        }
        1 {
            $Step.Status = 'Warning'; $Step.Message = 'CHKDSK devolvio 1. La documentacion lo asocia con errores encontrados y corregidos; revise el log porque esta ejecucion fue solo lectura.'
            $Step.Details['Outcome'] = 'IssuesReported'; $Step.Details['ExitMeaning'] = 'ErrorsFoundAndFixed'
            Add-SupportToolkitRecommendation -Session $Session -Message 'Respaldar datos y revisar SMART antes de programar una intervencion de disco.'
            $code = $exitCodes.PartialSuccess
        }
        2 {
            $Step.Status = 'Warning'; $Step.Message = 'CHKDSK devolvio 2: se realizo limpieza o no pudo realizarse porque no se uso una opcion de correccion.'
            $Step.Details['Outcome'] = 'CleanupRequired'; $Step.Details['ExitMeaning'] = 'CleanupPerformedOrNotPerformed'
            Add-SupportToolkitRecommendation -Session $Session -Message 'Revise la salida completa y el estado fisico antes de decidir una correccion offline.'
            $code = $exitCodes.PartialSuccess
        }
        3 {
            $Step.Status = 'Failed'; $Step.Message = 'CHKDSK devolvio 3: no pudo comprobar el disco, no pudo corregir errores o no obtuvo acceso al volumen.'
            $Step.Details['Outcome'] = 'Failed'; $Step.Details['ExitMeaning'] = 'CouldNotCheckOrFix'
            $code = $exitCodes.Failure
        }
        default {
            if ($Step.ExitCode -eq $exitCodes.InvalidRequest) { $code = $exitCodes.InvalidRequest }
            else { $code = $exitCodes.Failure }
            $Step.Status = 'Failed'; $Step.Message = ("CHKDSK devolvio un codigo no documentado para este flujo: {0}." -f $Step.ExitCode)
            $Step.Details['Outcome'] = 'Failed'; $Step.Details['ExitMeaning'] = 'UnexpectedExitCode'
        }
    }
    Save-SupportToolkitManifest -Session $Session
    return $code
}

function Set-SupportToolkitRestartPending {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)]$Step,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Recommendation
    )
    if ([int]$Step.ExitCode -ne $exitCodes.RebootRequired) { return $false }
    if ($null -eq $Step.Details -or -not ($Step.Details -is [Collections.IDictionary])) {
        $Step.Details = @{}
    }
    $Step.Details['VerificationPendingRestart'] = $true
    $Step.Status = 'Warning'
    $Step.Message = $Message
    Save-SupportToolkitManifest -Session $Session
    if ($Recommendation) {
        Add-SupportToolkitRecommendation -Session $Session -Message $Recommendation
    }
    return $true
}

function Invoke-SfcVerifyAction {
    param($Session)
    $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC VerifyOnly' -FilePath (Join-Path $script:ToolkitSystemDirectory 'sfc.exe') -ArgumentList @('/verifyonly') -SuccessExitCodes @(0, 3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
    $outcome = Set-SupportToolkitStepOutcome -Session $Session -Step $step -Outcome (Get-SfcOutcome -Step $step -Mode Verify)
    if (Test-SupportToolkitMissingExecutable $step) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $step -Message 'SFC VerifyOnly requiere reinicio; el diagnostico queda pendiente de verificacion.' -Recommendation 'Reinicie de manera controlada y repita SFC VerifyOnly en una nueva sesion.') {
        return $exitCodes.RebootRequired
    }
    if ($outcome.State -eq 'Repairable') {
        Add-SupportToolkitRecommendation -Session $Session -Message 'Si la corrupcion esta confirmada, ejecute DISM RestoreHealth antes de SFC ScanNow.'
    }
    return Get-SupportToolkitOutcomeExitCode -Outcome $outcome
}

function Invoke-DismScanAction {
    param($Session)
    $dism = Join-Path $script:ToolkitSystemDirectory 'Dism.exe'
    $check = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM CheckHealth' -FilePath $dism -ArgumentList @('/Online','/Cleanup-Image','/CheckHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $checkOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $check -Outcome (Get-DismOutcome -Step $check -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $check) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $check -Message 'DISM CheckHealth requiere reinicio; no se inicia ScanHealth antes de estabilizar el almacen.' -Recommendation 'Reinicie de manera controlada y repita DISM ScanHealth en una nueva sesion.') {
        return $exitCodes.RebootRequired
    }
    $scan = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM ScanHealth' -FilePath $dism -ArgumentList @('/Online','/Cleanup-Image','/ScanHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $scanOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $scan -Outcome (Get-DismOutcome -Step $scan -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $scan) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $scan -Message 'DISM ScanHealth requiere reinicio; el diagnostico queda pendiente de verificacion.' -Recommendation 'Reinicie de manera controlada y repita DISM ScanHealth en una nueva sesion.') {
        return $exitCodes.RebootRequired
    }
    if ($checkOutcome.State -eq 'Repairable' -or $scanOutcome.State -eq 'Repairable') {
        Add-SupportToolkitRecommendation -Session $Session -Message 'Existe evidencia para evaluar DISM RestoreHealth; no lo ejecute preventivamente sin revisar la causa.'
    }
    $codes = @((Get-SupportToolkitOutcomeExitCode $checkOutcome), (Get-SupportToolkitOutcomeExitCode $scanOutcome))
    if ($codes -contains $exitCodes.Failure) { return $exitCodes.Failure }
    if ($codes -contains $exitCodes.PartialSuccess) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Invoke-SfcRepairAction {
    param($Session)

    $sfcPath = Join-Path $script:ToolkitSystemDirectory 'sfc.exe'
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Prediagnostico obligatorio: SFC VerifyOnly.'
    $diagnostic = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC VerifyOnly pre-reparacion' -FilePath $sfcPath -ArgumentList @('/verifyonly') -SuccessExitCodes @(0, 3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
    $diagnosticOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $diagnostic -Outcome (Get-SfcOutcome -Step $diagnostic -Mode Verify)
    if (Test-SupportToolkitMissingExecutable $diagnostic) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $diagnostic -Message 'El prediagnostico SFC requiere reinicio; no se inicia una reparacion antes de estabilizar el sistema.' -Recommendation 'Reinicie de manera controlada y repita SFC Repair para obtener un prediagnostico nuevo.') {
        return $exitCodes.RebootRequired
    }

    switch ($diagnosticOutcome.State) {
        'Clean' {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'SFC ScanNow' -Status Skipped -Message 'VerifyOnly aporto evidencia Clean; no corresponde modificar archivos protegidos.')
            return $exitCodes.Success
        }
        'Repairable' { }
        { $_ -in @('Unknown','Unrepaired') } {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'SFC ScanNow' -Status Skipped -Message 'El prediagnostico no fue concluyente; se omite la reparacion.' -Details @{ DiagnosticOutcome = $diagnosticOutcome.State })
            return $exitCodes.PartialSuccess
        }
        default {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'SFC ScanNow' -Status Skipped -ExitCode 1 -Message 'El prediagnostico fallo o informo una condicion no reparable.' -Details @{ DiagnosticOutcome = $diagnosticOutcome.State })
            return $exitCodes.Failure
        }
    }

    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Ejecutar SFC /scannow?' -Risk 'SFC puede modificar archivos protegidos. Cierre aplicaciones y conserve energia estable.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'SFC ScanNow' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }
    $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC ScanNow' -FilePath $sfcPath -ArgumentList @('/scannow') -SuccessExitCodes @(0, 3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
    $outcome = Set-SupportToolkitStepOutcome -Session $Session -Step $step -Outcome (Get-SfcOutcome -Step $step -Mode Repair)
    if (Test-SupportToolkitMissingExecutable $step) { return $exitCodes.InvalidRequest }
    if ($step.ExitCode -eq 3010) {
        $step.Details['VerificationPendingRestart'] = $true
        $step.Status = 'Warning'
        $step.Message = 'SFC requiere reinicio; el outcome queda pendiente de verificacion posterior.'
        Save-SupportToolkitManifest -Session $Session
        Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie de manera controlada y ejecute SFC VerifyOnly en una nueva sesion.'
        return $exitCodes.RebootRequired
    }
    $repairCode = Get-SupportToolkitOutcomeExitCode $outcome
    if ($repairCode -eq $exitCodes.Failure) { return $repairCode }
    $verify = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC VerifyOnly post-reparacion' -FilePath $sfcPath -ArgumentList @('/verifyonly') -SuccessExitCodes @(0, 3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
    $verifyOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $verify -Outcome (Get-SfcOutcome -Step $verify -Mode Verify)
    if (Test-SupportToolkitMissingExecutable $verify) { return $exitCodes.InvalidRequest }
    if ($verify.ExitCode -eq 3010) {
        $verify.Details['VerificationPendingRestart'] = $true
        $verify.Status = 'Warning'
        $verify.Message = 'La verificacion requiere reinicio; la postcondicion sigue pendiente.'
        Save-SupportToolkitManifest -Session $Session
        return $exitCodes.RebootRequired
    }
    $verifyCode = Get-SupportToolkitOutcomeExitCode $verifyOutcome
    if ($verifyCode -eq $exitCodes.Failure) { return $verifyCode }
    if ($repairCode -eq $exitCodes.PartialSuccess -or $verifyCode -eq $exitCodes.PartialSuccess) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Invoke-DismRestoreHealthAction {
    param($Session)

    $dismPath = Join-Path $script:ToolkitSystemDirectory 'Dism.exe'
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Prediagnostico obligatorio: DISM CheckHealth + ScanHealth.'
    $check = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM CheckHealth pre-reparacion' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/CheckHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $checkOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $check -Outcome (Get-DismOutcome -Step $check -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $check) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $check -Message 'El prediagnostico DISM requiere reinicio; no se inicia ScanHealth ni reparacion.' -Recommendation 'Reinicie de manera controlada y repita DISM RestoreHealth para obtener un prediagnostico nuevo.') {
        return $exitCodes.RebootRequired
    }
    $scan = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM ScanHealth pre-reparacion' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/ScanHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $scanOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $scan -Outcome (Get-DismOutcome -Step $scan -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $scan) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $scan -Message 'El prediagnostico DISM requiere reinicio; no se inicia RestoreHealth.' -Recommendation 'Reinicie de manera controlada y repita DISM RestoreHealth para obtener un prediagnostico nuevo.') {
        return $exitCodes.RebootRequired
    }
    $diagnosticOutcomes = @($checkOutcome, $scanOutcome)
    if (@($diagnosticOutcomes | Where-Object { $_.State -in @('Failed','Unrepairable') }).Count -gt 0) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'DISM RestoreHealth' -Status Skipped -ExitCode 1 -Message 'El prediagnostico fallo o informo una condicion no reparable.' -Details @{ DiagnosticOutcomes = @($diagnosticOutcomes.State) })
        return $exitCodes.Failure
    }
    if (@($diagnosticOutcomes | Where-Object { $_.State -in @('Unknown','Unrepaired') }).Count -gt 0) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'DISM RestoreHealth' -Status Skipped -Message 'El prediagnostico no fue concluyente; se omite la reparacion.' -Details @{ DiagnosticOutcomes = @($diagnosticOutcomes.State) })
        return $exitCodes.PartialSuccess
    }
    if ($checkOutcome.State -eq 'Repairable' -and $scanOutcome.State -eq 'Clean') {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'DISM RestoreHealth' -Status Skipped -Message 'CheckHealth y ScanHealth dieron estados incompatibles; no se repara sobre evidencia contradictoria.' -Details @{ CheckHealth = $checkOutcome.State; ScanHealth = $scanOutcome.State })
        return $exitCodes.PartialSuccess
    }
    if ($scanOutcome.State -ne 'Repairable') {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'DISM RestoreHealth' -Status Skipped -Message 'CheckHealth y ScanHealth aportaron evidencia Clean; no corresponde modificar el almacen de componentes.')
        return $exitCodes.Success
    }

    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Ejecutar DISM /RestoreHealth?' -Risk 'DISM modifica el almacen de componentes y puede descargar contenido desde Windows Update.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'DISM RestoreHealth' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }
    $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM RestoreHealth' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/RestoreHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $outcome = Set-SupportToolkitStepOutcome -Session $Session -Step $step -Outcome (Get-DismOutcome -Step $step -Mode Repair)
    if (Test-SupportToolkitMissingExecutable $step) { return $exitCodes.InvalidRequest }
    if ($step.ExitCode -eq 3010) {
        $step.Details['VerificationPendingRestart'] = $true
        $step.Status = 'Warning'
        $step.Message = 'DISM requiere reinicio; el outcome queda pendiente de verificacion posterior.'
        Save-SupportToolkitManifest -Session $Session
        Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie de manera controlada y repita DISM ScanHealth en una nueva sesion.'
        return $exitCodes.RebootRequired
    }
    $repairCode = Get-SupportToolkitOutcomeExitCode $outcome
    if ($repairCode -eq $exitCodes.Failure) { return $repairCode }
    $verify = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM ScanHealth post-reparacion' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/ScanHealth','/NoRestart','/English') -SuccessExitCodes @(0, 3010)
    $verifyOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $verify -Outcome (Get-DismOutcome -Step $verify -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $verify) { return $exitCodes.InvalidRequest }
    if ($verify.ExitCode -eq 3010) {
        $verify.Details['VerificationPendingRestart'] = $true
        $verify.Status = 'Warning'
        $verify.Message = 'La verificacion DISM requiere reinicio; la postcondicion sigue pendiente.'
        Save-SupportToolkitManifest -Session $Session
        return $exitCodes.RebootRequired
    }
    $verifyCode = Get-SupportToolkitOutcomeExitCode $verifyOutcome
    if ($verifyCode -eq $exitCodes.Failure) { return $verifyCode }
    if ($repairCode -eq $exitCodes.PartialSuccess -or $verifyCode -eq $exitCodes.PartialSuccess) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Wait-ServiceState {
    param([string]$Name, [string]$State, [int]$Seconds = 30)
    $service = Get-Service -Name $Name -ErrorAction Stop
    $desiredState = [Enum]::Parse([System.ServiceProcess.ServiceControllerStatus], $State, $true)
    $service.WaitForStatus($desiredState, [TimeSpan]::FromSeconds($Seconds))
}

function Get-StableSupportServiceState {
    param([string]$Name)
    $service = Get-Service -Name $Name -ErrorAction Stop
    switch ($service.Status.ToString()) {
        'StartPending' { Wait-ServiceState -Name $Name -State Running }
        'ContinuePending' { Wait-ServiceState -Name $Name -State Running }
        'StopPending' { Wait-ServiceState -Name $Name -State Stopped }
        'PausePending' { Wait-ServiceState -Name $Name -State Paused }
    }
    $service = Get-Service -Name $Name -ErrorAction Stop
    $stableStatus = $service.Status.ToString()
    if ($stableStatus -eq 'Paused') { throw ("El servicio {0} esta Paused; reanude o detenga el servicio antes de reparar Windows Update." -f $Name) }
    if ($stableStatus -notin @('Running','Stopped')) { throw ("El servicio {0} no alcanzo un estado estable: {1}." -f $Name, $stableStatus) }
    $configuration = Get-CimInstance -ClassName Win32_Service -Filter ("Name='{0}'" -f $Name) -ErrorAction Stop
    return [pscustomobject]@{ Name = $Name; Status = $stableStatus; StartMode = $configuration.StartMode }
}

function Get-UniqueSiblingPath {
    param([string]$Path, [string]$Tag, [string]$SessionId)
    $candidate = '{0}.TecnicoPc{1}-{2}' -f $Path, $Tag, $SessionId
    $counter = 1
    while (Test-Path -LiteralPath $candidate) {
        $candidate = '{0}.TecnicoPc{1}-{2}-{3}' -f $Path, $Tag, $SessionId, $counter
        $counter++
    }
    return $candidate
}

function Stop-SupportTargetServices {
    param($Session, [string[]]$Names, [string]$Phase, [switch]$BestEffort)
    $allStopped = $true
    foreach ($name in $Names) {
        try {
            $service = Get-Service -Name $name -ErrorAction Stop
            if ($service.Status -ne 'Stopped') {
                Stop-Service -Name $name -ErrorAction Stop
                Wait-ServiceState -Name $name -State Stopped
            }
            $service = Get-Service -Name $name -ErrorAction Stop
            if ($service.Status -ne 'Stopped') { throw ("Estado final inesperado: {0}" -f $service.Status) }
            [void](Add-SupportToolkitStepResult -Session $Session -Name ("{0}: detener {1}" -f $Phase, $name) -Status Success -Message 'Estado verificado: Stopped.')
        }
        catch {
            $allStopped = $false
            $status = if ($BestEffort) { 'Warning' } else { 'Failed' }
            [void](Add-SupportToolkitStepResult -Session $Session -Name ("{0}: detener {1}" -f $Phase, $name) -Status $status -ExitCode 1 -Message $_.Exception.Message)
            if (-not $BestEffort) { break }
        }
    }
    return $allStopped
}

function Restore-SupportServiceStates {
    param($Session, [hashtable]$OriginalStates, [string]$Phase, [int]$Attempts = 2)
    for ($attempt = 1; $attempt -le $Attempts; $attempt++) {
        $allExact = $true
        foreach ($name in $OriginalStates.Keys) {
            $desired = [string]$OriginalStates[$name].Status
            try {
                $service = Get-Service -Name $name -ErrorAction Stop
                if ($desired -eq 'Running' -and $service.Status -ne 'Running') {
                    if ($service.Status -eq 'Paused') { Resume-Service -Name $name -ErrorAction Stop }
                    else { Start-Service -Name $name -ErrorAction Stop }
                    Wait-ServiceState -Name $name -State Running
                }
                elseif ($desired -eq 'Stopped' -and $service.Status -ne 'Stopped') {
                    Stop-Service -Name $name -ErrorAction Stop
                    Wait-ServiceState -Name $name -State Stopped
                }
                $actual = (Get-Service -Name $name -ErrorAction Stop).Status.ToString()
                if ($actual -ne $desired) { throw ("Esperado {0}; actual {1}." -f $desired, $actual) }
                [void](Add-SupportToolkitStepResult -Session $Session -Name ("{0}: restaurar {1} (intento {2})" -f $Phase, $name, $attempt) -Status Success -Message ("Estado exacto verificado: {0}." -f $desired))
            }
            catch {
                $allExact = $false
                $attemptStatus = if ($attempt -lt $Attempts) { 'Warning' } else { 'Failed' }
                [void](Add-SupportToolkitStepResult -Session $Session -Name ("{0}: restaurar {1} (intento {2})" -f $Phase, $name, $attempt) -Status $attemptStatus -ExitCode 1 -Message $_.Exception.Message)
            }
        }
        if ($allExact) { return $true }
        if ($attempt -lt $Attempts) { Start-Sleep -Seconds 2 }
    }
    return $false
}

function Rollback-SupportUpdateCaches {
    param($Session, [object[]]$RenamedCaches)
    $rollbackOk = $true
    $items = @($RenamedCaches)
    [Array]::Reverse($items)
    foreach ($item in $items) {
        $preservedPaths = New-Object Collections.ArrayList
        try {
            $restored = $false
            for ($attempt = 1; $attempt -le 2 -and -not $restored; $attempt++) {
                if (Test-Path -LiteralPath $item.Original) {
                    $preservedPath = Get-UniqueSiblingPath -Path $item.Original -Tag 'FailedAttempt' -SessionId $Session.SessionId
                    Rename-Item -LiteralPath $item.Original -NewName (Split-Path $preservedPath -Leaf) -ErrorAction Stop
                    [void]$preservedPaths.Add($preservedPath)
                    [void](Add-SupportToolkitStepResult -Session $Session -Name ("Preservar intento fallido {0}" -f (Split-Path $item.Original -Leaf)) -Status Warning -Message 'El contenido recreado se preservo; no se elimino.' -Details @{ PreservedPath = $preservedPath })
                }
                if (-not (Test-Path -LiteralPath $item.Backup)) { throw ("No existe el backup transaccional: {0}" -f $item.Backup) }
                try {
                    Rename-Item -LiteralPath $item.Backup -NewName (Split-Path $item.Original -Leaf) -ErrorAction Stop
                    $restored = $true
                }
                catch {
                    if ($attempt -ge 2) { throw }
                }
            }
            if (-not $restored) { throw 'No se pudo restaurar el backup transaccional.' }
            [void](Add-SupportToolkitStepResult -Session $Session -Name ("Rollback cache {0}" -f (Split-Path $item.Original -Leaf)) -Status Success -Message 'Backup restaurado al nombre original.' -Details @{ RestoredFrom = $item.Backup })
        }
        catch {
            $rollbackOk = $false
            if ($preservedPaths.Count -gt 0 -and -not (Test-Path -LiteralPath $item.Original)) {
                $lastPreserved = $preservedPaths[$preservedPaths.Count - 1]
                try { Rename-Item -LiteralPath $lastPreserved -NewName (Split-Path $item.Original -Leaf) -ErrorAction Stop } catch { }
            }
            [void](Add-SupportToolkitStepResult -Session $Session -Name ("Rollback cache {0}" -f (Split-Path $item.Original -Leaf)) -Status Failed -ExitCode 1 -Message $_.Exception.Message)
        }
    }
    return $rollbackOk
}

function Invoke-WindowsUpdateRepairAction {
    param($Session)
    $mutex = $null
    $mutexHeld = $false
    $mutexName = 'Global\TecnicoPc.WindowsUpdateRepair.v1'
    try {
        try {
            $createdNew = $false
            $mutex = New-Object Threading.Mutex($false, $mutexName, [ref]$createdNew)
            try { $mutexHeld = $mutex.WaitOne(0) }
            catch [Threading.AbandonedMutexException] {
                $mutexHeld = $true
                [void](Add-SupportToolkitStepResult -Session $Session -Name 'Mutex Windows Update' -Status Warning -Message 'Se recupero un mutex abandonado; el preflight verificara artefactos y estados antes de continuar.')
            }
        }
        catch {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'Mutex Windows Update' -Status Failed -ExitCode 1 -Message ("No se pudo crear/adquirir el mutex global: {0}" -f $_.Exception.Message))
            return $exitCodes.Failure
        }
        if (-not $mutexHeld) {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'Mutex Windows Update' -Status Failed -ExitCode $exitCodes.InvalidRequest -Message 'Otra instancia de WindowsUpdateRepair esta activa. No se inicia una transaccion concurrente.')
            return $exitCodes.InvalidRequest
        }
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Mutex Windows Update' -Status Success -Message 'Exclusion mutua global adquirida hasta finalizar commit/rollback/finally.' -Details @{ Name = $mutexName; CreatedNew = $createdNew })

        $serviceNames = @('wuauserv','bits','cryptsvc')
        $cachePaths = @((Join-Path $script:ToolkitWindowsDirectory 'SoftwareDistribution'), (Join-Path $script:ToolkitSystemDirectory 'catroot2'))

    $previousArtifacts = New-Object Collections.ArrayList
    foreach ($cachePath in $cachePaths) {
        $parent = Split-Path $cachePath -Parent
        $leaf = Split-Path $cachePath -Leaf
        foreach ($pattern in @(("{0}.TecnicoPcBackup-*" -f $leaf), ("{0}.TecnicoPcFailedAttempt-*" -f $leaf))) {
            foreach ($existing in @(Get-ChildItem -LiteralPath $parent -Filter $pattern -Force -ErrorAction Stop)) { [void]$previousArtifacts.Add($existing.FullName) }
        }
    }
    if ($previousArtifacts.Count -gt 0) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Preflight backups Windows Update' -Status Failed -ExitCode $exitCodes.InvalidRequest -Message 'Existen backups/intentos previos. Verifiquelos y resuelvalos antes de una nueva reparacion.' -Details @{ ExistingPaths = @($previousArtifacts) })
        return $exitCodes.InvalidRequest
    }

    $originalStates = @{}
    try {
        foreach ($name in $serviceNames) { $originalStates[$name] = Get-StableSupportServiceState -Name $name }
    }
    catch {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Preflight servicios Windows Update' -Status Failed -ExitCode 1 -Message $_.Exception.Message)
        return $exitCodes.Failure
    }
    $statesPath = Export-SupportToolkitJson -Session $Session -Name 'windows-update-services-before' -InputObject $originalStates -Depth 5
    [void](Add-SupportToolkitStepResult -Session $Session -Name 'Registrar estado de servicios' -Status Success -Message 'Solo se aceptaron estados estables Running/Stopped.' -Details @{ ArtifactPath = $statesPath })

    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Restablecer de forma reversible las caches de Windows Update?' -Risk 'Se detendran temporalmente servicios. Los backups se conservaran y bloquearan otra ejecucion hasta su revision.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Windows Update Repair' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }

    $renamed = New-Object Collections.ArrayList
    $resultCode = $exitCodes.Failure
    $statesVerified = $false
    try {
        if (-not (Stop-SupportTargetServices -Session $Session -Names $serviceNames -Phase 'Transaccion')) { throw 'No se pudieron detener todos los servicios objetivo.' }
        foreach ($name in $serviceNames) {
            if ((Get-Service -Name $name -ErrorAction Stop).Status -ne 'Stopped') { throw ("El servicio {0} se reactivo antes del rename." -f $name) }
        }
        foreach ($cachePath in $cachePaths) {
            if (-not (Test-Path -LiteralPath $cachePath -PathType Container)) {
                [void](Add-SupportToolkitStepResult -Session $Session -Name ("Respaldar {0}" -f (Split-Path $cachePath -Leaf)) -Status Skipped -Message 'La cache no existia.')
                continue
            }
            $backupPath = Get-UniqueSiblingPath -Path $cachePath -Tag 'Backup' -SessionId $Session.SessionId
            Rename-Item -LiteralPath $cachePath -NewName (Split-Path $backupPath -Leaf) -ErrorAction Stop
            [void]$renamed.Add([pscustomobject]@{ Original = $cachePath; Backup = $backupPath })
            [void](Add-SupportToolkitStepResult -Session $Session -Name ("Respaldar {0}" -f (Split-Path $cachePath -Leaf)) -Status Success -Message 'Cache renombrada; no se eliminaron datos.' -Details @{ Original = $cachePath; Backup = $backupPath })
        }
        $statesVerified = Restore-SupportServiceStates -Session $Session -OriginalStates $originalStates -Phase 'Commit' -Attempts 2
        if (-not $statesVerified) {
            throw 'No se pudo restaurar y verificar el estado exacto de los servicios despues de los renames.'
        }
        Add-SupportToolkitRecommendation -Session $Session -Message 'Los backups se conservaron. Verifique Windows Update y resuelvalos antes de ejecutar nuevamente esta accion.'
        $resultCode = $exitCodes.Success
    }
    catch {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Transaccion Windows Update' -Status Failed -ExitCode 1 -Message $_.Exception.Message)
        [void](Stop-SupportTargetServices -Session $Session -Names $serviceNames -Phase 'Recovery' -BestEffort)
        $rollbackOk = Rollback-SupportUpdateCaches -Session $Session -RenamedCaches @($renamed)
        $statesVerified = Restore-SupportServiceStates -Session $Session -OriginalStates $originalStates -Phase 'Recovery' -Attempts 2
        if (-not $rollbackOk -or -not $statesVerified) {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Recovery incompleto: no continue con reparaciones hasta revisar caches preservadas y estados de servicios.'
        }
        $resultCode = $exitCodes.Failure
    }
    finally {
        if (-not $statesVerified) {
            $statesVerified = Restore-SupportServiceStates -Session $Session -OriginalStates $originalStates -Phase 'Finally' -Attempts 1
            if (-not $statesVerified) {
                Add-SupportToolkitRecommendation -Session $Session -Message 'No se pudo verificar el estado original exacto de todos los servicios en finally; requiere intervencion inmediata.'
                $resultCode = $exitCodes.Failure
            }
        }
    }
        return $resultCode
    }
    finally {
        if ($mutexHeld -and $null -ne $mutex) {
            try { $mutex.ReleaseMutex() } catch { }
        }
        if ($null -ne $mutex) { $mutex.Dispose() }
    }
}
function Invoke-DefenderScanAction {
    param($Session)
    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Iniciar un analisis completo de Microsoft Defender?' -Risk 'El analisis puede consumir CPU y disco durante un periodo prolongado.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Defender FullScan' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }
    if (-not (Get-Command Start-MpScan -ErrorAction SilentlyContinue)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Defender FullScan' -Status Failed -ExitCode $exitCodes.InvalidRequest -Message 'Start-MpScan no esta disponible; compruebe el antivirus activo.')
        return $exitCodes.InvalidRequest
    }
    $startResult = Add-PowerShellStep -Session $Session -Name 'Iniciar Defender FullScan' -ScriptBlock { Start-MpScan -ScanType FullScan -ErrorAction Stop; [pscustomobject]@{ RequestAcceptedAt = Get-Date } }
    if (-not $startResult.Succeeded) { return $exitCodes.Failure }
    $statusResult = Add-PowerShellStep -Session $Session -Name 'Consultar estado de Defender' -ScriptBlock { Get-MpComputerStatus -ErrorAction Stop | Select-Object AntivirusEnabled, RealTimeProtectionEnabled, FullScanAge, FullScanStartTime, FullScanEndTime } -ArtifactName 'defender-status'
    Add-SupportToolkitRecommendation -Session $Session -Message 'La orden de analisis fue aceptada. Confirme luego el resultado en Seguridad de Windows; no se informa una deteccion como resuelta sin evidencia.'
    if (-not $statusResult.Succeeded) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Get-CanonicalUserTempRoot {
    $localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if ([string]::IsNullOrWhiteSpace($localAppData)) {
        throw 'Windows no devolvio el Known Folder LocalApplicationData del usuario actual.'
    }
    return [IO.Path]::GetFullPath((Join-Path $localAppData 'Temp')).TrimEnd('\')
}

function Test-SafeCleanupRoot {
    param(
        [string]$Path,
        [Parameter(Mandatory = $true)][string]$ExpectedCanonicalPath
    )
    if ([string]::IsNullOrWhiteSpace($Path)) { return $false }
    try {
        $full = [IO.Path]::GetFullPath($Path).TrimEnd('\')
        $expected = [IO.Path]::GetFullPath($ExpectedCanonicalPath).TrimEnd('\')
    }
    catch { return $false }
    if (-not $full.Equals($expected, [StringComparison]::OrdinalIgnoreCase)) { return $false }
    if ($full.StartsWith('\\', [StringComparison]::Ordinal)) { return $false }
    try {
        $driveRoot = [IO.Path]::GetPathRoot($full)
        $drive = New-Object IO.DriveInfo($driveRoot)
        if ($drive.DriveType -ne [IO.DriveType]::Fixed) { return $false }
        if (-not (Test-Path -LiteralPath $full -PathType Container)) { return $false }
        $item = Get-Item -LiteralPath $full -Force -ErrorAction Stop
        $ancestor = $item
        while ($ancestor) {
            if (($ancestor.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { return $false }
            $ancestor = $ancestor.Parent
        }
    }
    catch { return $false }
    return $true
}

function Remove-SafeTempDirectFiles {
    param([string]$Root, [string]$ExpectedCanonicalPath, [datetime]$OlderThan)
    if (-not (Test-SafeCleanupRoot -Path $Root -ExpectedCanonicalPath $ExpectedCanonicalPath)) { throw 'El root dejo de coincidir con el Temp canonico antes de enumerarlo.' }
    $allowedExtensions = @('.tmp', '.temp')
    $stats = [ordered]@{ Root=$Root; Scope='DirectTemporaryFilesOnly'; AllowedExtensions=$allowedExtensions; RemovedFiles=0; FreedBytes=[int64]0; SkippedFiles=0; SkippedNonTemporaryFiles=0; SkippedDirectories=0; SkippedReparsePoints=0; Errors=0 }
    $enumerationErrors = @()
    $children = @(Get-ChildItem -LiteralPath $Root -Force -ErrorAction SilentlyContinue -ErrorVariable +enumerationErrors)
    $stats.Errors += $enumerationErrors.Count
    foreach ($child in $children) {
        try {
            if (-not (Test-SafeCleanupRoot -Path $Root -ExpectedCanonicalPath $ExpectedCanonicalPath)) { throw 'El Temp canonico cambio durante la operacion; se detiene la limpieza.' }
            if (($child.Attributes -band [IO.FileAttributes]::ReparsePoint) -ne 0) { $stats.SkippedReparsePoints++; continue }
            if ($child.PSIsContainer) {
                # No se desciende en directorios ni se usa -Recurse en este flujo.
                $stats.SkippedDirectories++
                continue
            }
            # Una allowlist evita clasificar por error documentos u otros archivos del usuario como temporales.
            if ($allowedExtensions -notcontains $child.Extension) { $stats.SkippedNonTemporaryFiles++; continue }
            if ($child.LastWriteTime -ge $OlderThan) { $stats.SkippedFiles++; continue }
            if (-not ([IO.Path]::GetFullPath($child.DirectoryName).TrimEnd('\')).Equals($ExpectedCanonicalPath, [StringComparison]::OrdinalIgnoreCase)) { throw 'El archivo ya no pertenece al Temp canonico.' }
            $length = [int64]$child.Length
            Remove-Item -LiteralPath $child.FullName -Force -ErrorAction Stop
            $stats.RemovedFiles++
            $stats.FreedBytes += $length
        }
        catch { $stats.Errors++ }
    }
    return [pscustomobject]$stats
}

function Invoke-TempCleanSafeAction {
    param($Session)
    if (Test-SupportToolkitAdministrator) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Limpieza temporal segura' -Status Skipped -ExitCode $exitCodes.PartialSuccess -Message 'La limpieza del Temp del usuario se omite en un proceso elevado para no cruzar una frontera user-writable con privilegios administrativos.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'Ejecute 11-temp-clean-safe.bat desde una consola NO elevada. Windows Temp no se limpia automaticamente.'
        return $exitCodes.PartialSuccess
    }

    try { $root = Get-CanonicalUserTempRoot }
    catch {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Validar Temp canonico del usuario' -Status Failed -ExitCode 1 -Message $_.Exception.Message)
        return $exitCodes.Failure
    }
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Temp canonico del usuario: {0}" -f $root)
    if (-not (Test-SafeCleanupRoot -Path $root -ExpectedCanonicalPath $root)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Validar Temp canonico del usuario' -Status Failed -ExitCode 1 -Message 'El Known Folder no existe, no esta en una unidad Fixed o contiene un reparse point; no se elimino nada.')
        return $exitCodes.Failure
    }
    [void](Add-SupportToolkitStepResult -Session $Session -Name 'Validar Temp canonico del usuario' -Status Success -Message 'Ruta exacta obtenida por Known Folder; proceso no elevado; solo archivos directos .tmp/.temp.')

    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt ("¿Eliminar solo archivos DIRECTOS .tmp/.temp con mas de 24 horas en: {0}?" -f $root) -Risk 'No se ingresa en directorios, no se usa %TEMP% y no se toca Windows Temp. Se omiten reparse points, archivos recientes y otras extensiones.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Limpieza temporal segura' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }

    $results = New-Object Collections.ArrayList
    $result = Add-PowerShellStep -Session $Session -Name ("Limpiar archivos directos en {0}" -f $root) -ScriptBlock {
        Remove-SafeTempDirectFiles -Root $root -ExpectedCanonicalPath $root -OlderThan (Get-Date).AddHours(-24)
    }
    if ($result.Succeeded) {
        [void]$results.Add($result.Data)
        if ($result.Data.Errors -gt 0) {
            $result.Step.Status = 'Warning'
            $result.Step.Message = 'Limpieza completada con elementos que no pudieron procesarse o con una revalidacion fallida.'
            Save-SupportToolkitManifest -Session $Session
        }
    }
    else { return $exitCodes.Failure }

    $reportPath = Export-SupportToolkitJson -Session $Session -Name 'temp-clean-report' -InputObject $results -Depth 6
    $freed = [int64](($results | Measure-Object -Property FreedBytes -Sum).Sum)
    $removed = [int](($results | Measure-Object -Property RemovedFiles -Sum).Sum)
    $skipped = [int](($results | Measure-Object -Property SkippedFiles -Sum).Sum) + [int](($results | Measure-Object -Property SkippedNonTemporaryFiles -Sum).Sum) + [int](($results | Measure-Object -Property SkippedDirectories -Sum).Sum) + [int](($results | Measure-Object -Property SkippedReparsePoints -Sum).Sum)
    $errors = [int](($results | Measure-Object -Property Errors -Sum).Sum)
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Liberado: {0:N0} bytes; archivos eliminados: {1}; omitidos: {2}; errores: {3}. Informe: {4}" -f $freed, $removed, $skipped, $errors, $reportPath)
    if ($results.Count -eq 0) { return $exitCodes.Failure }
    if (@($results | Where-Object { $_.Errors -gt 0 }).Count -gt 0) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}

function Invoke-StartupDiagnosticsAction {
    param($Session)
    $startup = Add-PowerShellStep -Session $Session -Name 'Programas de inicio (CIM)' -ScriptBlock { Get-CimInstance Win32_StartupCommand | Select-Object Name, Command, Location, User } -ArtifactName 'startup-programs' -AsArray
    $processes = Add-PowerShellStep -Session $Session -Name 'Procesos activos' -ScriptBlock { Get-Process | Sort-Object CPU -Descending | Select-Object Name, Id, CPU, WorkingSet64, StartTime -ErrorAction SilentlyContinue } -ArtifactName 'processes' -AsArray
    return Get-ActionAggregateCode -Results @($startup.Step, $processes.Step) -AllowPartial
}

function Invoke-EventLogExportAction {
    param($Session)
    $wevtutil = Join-Path $script:ToolkitSystemDirectory 'wevtutil.exe'
    $results = @()
    foreach ($logName in @('System','Application')) {
        $destination = New-SupportToolkitArtifactPath -Session $Session -Name ("{0}-events" -f $logName.ToLowerInvariant()) -Extension 'evtx'
        $results += Invoke-SupportToolkitNativeProcess -Session $Session -Name ("Exportar eventos {0}" -f $logName) -FilePath $wevtutil -ArgumentList @('epl', $logName, $destination, '/ow:false')
    }
    return Get-ActionAggregateCode -Results $results -AllowPartial
}

function Get-SupportToolkitBootExecute {
    $path = 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager'
    $value = (Get-ItemProperty -LiteralPath $path -Name BootExecute -ErrorAction Stop).BootExecute
    return @($value)
}

function Get-SupportToolkitVolumeDirty {
    $deviceId = $script:ToolkitSystemVolume.Replace("'", "''")
    $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $deviceId) -ErrorAction Stop
    if ($null -eq $disk -or $null -eq $disk.VolumeDirty) { return $null }
    return [bool]$disk.VolumeDirty
}

function Test-SupportToolkitBootExecuteSchedulesAutochk {
    param([string[]]$BootExecute)
    $text = $BootExecute -join ' '
    if ($text -notmatch '(?i)\bautocheck\s+autochk\b') { return $false }
    if ($script:ToolkitSystemVolume -notmatch '^[A-Za-z]:$') { return $false }
    $driveLetter = $script:ToolkitSystemVolume.Substring(0, 1)
    foreach ($match in [regex]::Matches($text, '(?i)/k:([a-z]+)')) {
        if ($match.Groups[1].Value.IndexOf($driveLetter, [StringComparison]::OrdinalIgnoreCase) -ge 0) { return $false }
    }

    foreach ($entry in $BootExecute) {
        if ($entry -notmatch '(?i)\bautocheck\s+autochk\b') { continue }
        foreach ($token in @($entry -split '\s+')) {
            $normalized = ([string]$token).Trim('"').TrimEnd('\')
            if ($normalized -eq '*') { return $true }
            if ($normalized.StartsWith('\??\', [StringComparison]::OrdinalIgnoreCase)) {
                $normalized = $normalized.Substring(4).TrimEnd('\')
            }
            if ($normalized.Equals($script:ToolkitSystemVolume, [StringComparison]::OrdinalIgnoreCase)) { return $true }
        }
    }
    return $false
}

function Restore-SupportToolkitBootExecute {
    param($Session, [string[]]$OriginalValue, [string]$Reason)
    try {
        $path = 'Registry::HKEY_LOCAL_MACHINE\SYSTEM\CurrentControlSet\Control\Session Manager'
        Set-ItemProperty -LiteralPath $path -Name BootExecute -Value ([string[]]$OriginalValue) -ErrorAction Stop
        $restored = Get-SupportToolkitBootExecute
        if (($restored -join "`0") -ne ($OriginalValue -join "`0")) { throw 'La verificacion de BootExecute no coincide con el valor original.' }
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Rollback BootExecute' -Status Success -Message $Reason -Details @{ BootExecute = $restored })
        return $true
    }
    catch {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Rollback BootExecute' -Status Failed -ExitCode 1 -Message $_.Exception.Message)
        return $false
    }
}

function Invoke-DiskRepairScheduledAction {
    param($Session)
    Add-SupportToolkitRecommendation -Session $Session -Message 'CHKDSK /r no se automatiza: respalde datos y descarte falla fisica/SMART antes de una lectura intensiva.'

    $beforeResult = Add-PowerShellStep -Session $Session -Name 'Capturar estado de agenda de disco' -ScriptBlock {
        [pscustomobject]@{ BootExecute = @(Get-SupportToolkitBootExecute); VolumeDirty = Get-SupportToolkitVolumeDirty; SystemDrive = $script:ToolkitSystemVolume }
    } -ArtifactName 'disk-schedule-before'
    if (-not $beforeResult.Succeeded -or $null -eq $beforeResult.Data.VolumeDirty) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Validar estado de agenda' -Status Failed -ExitCode 1 -Message 'No se pudo obtener BootExecute y VolumeDirty de forma verificable.')
        return $exitCodes.Failure
    }
    $before = $beforeResult.Data
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Agenda actual: VolumeDirty={0}; BootExecute={1}" -f $before.VolumeDirty, ($before.BootExecute -join ' | '))
    $risk = 'Se modificaran BootExecute y el dirty bit. El dirty bit no tiene rollback seguro sin completar una comprobacion; no interrumpa energia.'
    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt ("¿Solicitar comprobacion automatica de {0} en el proximo arranque?" -f $script:ToolkitSystemVolume) -Risk $risk -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Programar comprobacion de disco' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }

    $chkntfs = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Configurar Autochk para el volumen' -FilePath (Join-Path $script:ToolkitSystemDirectory 'chkntfs.exe') -ArgumentList @('/C', $script:ToolkitSystemVolume)
    if ($chkntfs.Status -eq 'Failed') {
        [void](Restore-SupportToolkitBootExecute -Session $Session -OriginalValue $before.BootExecute -Reason 'chkntfs fallo antes de establecer una agenda verificable.')
        if (Test-SupportToolkitMissingExecutable $chkntfs) { return $exitCodes.InvalidRequest }
        return $exitCodes.Failure
    }

    $fsutil = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Marcar volumen para comprobacion' -FilePath (Join-Path $script:ToolkitSystemDirectory 'fsutil.exe') -ArgumentList @('dirty','set',$script:ToolkitSystemVolume)
    $afterResult = Add-PowerShellStep -Session $Session -Name 'Verificar agenda efectiva de disco' -ScriptBlock {
        [pscustomobject]@{ BootExecute = @(Get-SupportToolkitBootExecute); VolumeDirty = Get-SupportToolkitVolumeDirty; SystemDrive = $script:ToolkitSystemVolume }
    } -ArtifactName 'disk-schedule-after'

    $effective = $false
    if ($afterResult.Succeeded -and $null -ne $afterResult.Data.VolumeDirty) {
        $effective = ([bool]$afterResult.Data.VolumeDirty) -and (Test-SupportToolkitBootExecuteSchedulesAutochk -BootExecute $afterResult.Data.BootExecute)
    }
    if ($effective) {
        $afterResult.Step.Details['ScheduleEffective'] = $true
        $afterResult.Step.Details['DirtyBitRollbackSafe'] = $false
        $afterResult.Step.Message = 'VolumeDirty y BootExecute confirman una comprobacion automatica pendiente.'
        if ($fsutil.Status -eq 'Failed') {
            $fsutil.Status = 'Warning'
            $fsutil.Message = 'fsutil informo fallo, pero el estado final confirma que el volumen queda agendado.'
        }
        Save-SupportToolkitManifest -Session $Session
        Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie de manera controlada. No intente limpiar manualmente el dirty bit; deje finalizar Autochk.'
        if (Test-SupportToolkitMissingExecutable $fsutil) { return $exitCodes.InvalidRequest }
        return $exitCodes.RebootRequired
    }

    $dirtyKnownFalse = $afterResult.Succeeded -and $null -ne $afterResult.Data.VolumeDirty -and -not [bool]$afterResult.Data.VolumeDirty
    if ($dirtyKnownFalse) {
        [void](Restore-SupportToolkitBootExecute -Session $Session -OriginalValue $before.BootExecute -Reason 'El dirty bit no quedo activo; se restauro BootExecute al estado original.')
    }
    else {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Rollback BootExecute' -Status Skipped -Message 'No se revierte BootExecute porque el dirty bit esta activo o no pudo verificarse con seguridad.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'El dirty bit esta activo o es desconocido y no existe rollback seguro sin comprobar el volumen. Verifique BootExecute/VolumeDirty antes de reiniciar.'
    }
    if (Test-SupportToolkitMissingExecutable $fsutil) { return $exitCodes.InvalidRequest }
    return $exitCodes.Failure
}

function Invoke-RamTestAction {
    param($Session)
    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Abrir Diagnostico de memoria de Windows?' -Risk 'Guarde el trabajo. La herramienta oficial ofrecera reiniciar ahora o en el proximo inicio; el toolkit no reinicia automaticamente.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Diagnostico de memoria' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
        return $exitCodes.Cancelled
    }
    $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Abrir Diagnostico de memoria' -FilePath (Join-Path $script:ToolkitSystemDirectory 'mdsched.exe')
    return Get-ActionAggregateCode -Results @($step)
}

function Get-SupportToolkitStepText {
    param($Step)
    $parts = New-Object Collections.Generic.List[string]
    foreach ($path in @($Step.StdOutPath, $Step.StdErrPath)) {
        if ($path -and (Test-Path -LiteralPath $path -PathType Leaf)) {
            # Common.ps1 persiste stdout/stderr como UTF-8 sin BOM; WinPS 5.1 requiere Encoding explicito.
            try {
                $rawText = Get-Content -LiteralPath $path -Raw -Encoding UTF8 -ErrorAction Stop
                if ($null -ne $rawText) { $parts.Add(($rawText -replace "`0", '')) }
            }
            catch { }
        }
    }
    return ($parts -join "`n")
}

function New-SupportToolkitOutcome {
    param(
        [ValidateSet('Clean','Repairable','Repaired','Unrepaired','Unrepairable','Unknown','Failed')][string]$State,
        [string]$Parser,
        [string]$Evidence
    )
    return [pscustomobject]@{ State = $State; Parser = $Parser; Evidence = $Evidence }
}

function Get-DismOutcome {
    param($Step, [ValidateSet('Diagnostic','Repair')][string]$Mode)
    $text = Get-SupportToolkitStepText -Step $Step
    $parser = "DISM-$Mode-English-v1"

    if ($text -match '(?i)component store (?:cannot be repaired|is not repairable)') {
        return New-SupportToolkitOutcome -State Unrepairable -Parser $parser -Evidence 'DISM_COMPONENT_STORE_UNREPAIRABLE'
    }
    if ($text -match '(?i)source files could not be found|restore operation failed|corruption could not be repaired') {
        return New-SupportToolkitOutcome -State Unrepaired -Parser $parser -Evidence 'DISM_REPAIR_NOT_COMPLETED'
    }
    if ($Step.Status -eq 'Failed') {
        return New-SupportToolkitOutcome -State Failed -Parser $parser -Evidence ("NATIVE_EXIT_{0}" -f $Step.ExitCode)
    }
    if ($Mode -eq 'Repair' -and $text -match '(?i)restore operation completed successfully') {
        return New-SupportToolkitOutcome -State Repaired -Parser $parser -Evidence 'DISM_RESTORE_COMPLETED'
    }
    if ($text -match '(?i)no component store corruption detected|component store corruption was not detected') {
        return New-SupportToolkitOutcome -State Clean -Parser $parser -Evidence 'DISM_NO_CORRUPTION'
    }
    if ($text -match '(?i)component store (?:is )?repairable|component store corruption (?:was )?detected') {
        return New-SupportToolkitOutcome -State Repairable -Parser $parser -Evidence 'DISM_REPAIRABLE_CORRUPTION'
    }
    return New-SupportToolkitOutcome -State Unknown -Parser $parser -Evidence 'DISM_OUTPUT_NOT_RECOGNIZED'
}

function Get-SfcOutcome {
    param($Step, [ValidateSet('Verify','Repair')][string]$Mode)
    $text = Get-SupportToolkitStepText -Step $Step
    $parser = "SFC-$Mode-en-es-v1"

    if ($text -match '(?i)found corrupt files but was unable to fix|encontr[oó] archivos da[nñ]ados,? pero no pudo reparar') {
        return New-SupportToolkitOutcome -State Unrepaired -Parser $parser -Evidence 'SFC_CORRUPTION_NOT_FULLY_REPAIRED'
    }
    if ($text -match '(?i)could not perform the requested operation|no pudo realizar la operaci[oó]n solicitada') {
        return New-SupportToolkitOutcome -State Failed -Parser $parser -Evidence 'SFC_OPERATION_NOT_PERFORMED'
    }
    if ($Step.Status -eq 'Failed') {
        return New-SupportToolkitOutcome -State Failed -Parser $parser -Evidence ("NATIVE_EXIT_{0}" -f $Step.ExitCode)
    }
    if ($Mode -eq 'Repair' -and $text -match '(?i)found corrupt files and successfully repaired|encontr[oó] archivos da[nñ]ados y los repar[oó] correctamente') {
        return New-SupportToolkitOutcome -State Repaired -Parser $parser -Evidence 'SFC_FILES_REPAIRED'
    }
    if ($text -match '(?i)did not find any integrity violations|no encontr[oó] ninguna infracci[oó]n de integridad') {
        return New-SupportToolkitOutcome -State Clean -Parser $parser -Evidence 'SFC_NO_INTEGRITY_VIOLATIONS'
    }
    if ($text -match '(?i)found integrity violations|encontr[oó] (?:infracciones? de integridad|archivos da[nñ]ados)') {
        return New-SupportToolkitOutcome -State Repairable -Parser $parser -Evidence 'SFC_INTEGRITY_VIOLATIONS'
    }
    return New-SupportToolkitOutcome -State Unknown -Parser $parser -Evidence 'SFC_LOCALIZED_OUTPUT_NOT_RECOGNIZED'
}

function Set-SupportToolkitStepOutcome {
    param($Session, $Step, $Outcome)
    if ($null -eq $Step.Details -or -not ($Step.Details -is [Collections.IDictionary])) {
        $Step.Details = @{}
    }
    $Step.Details['Outcome'] = $Outcome.State
    $Step.Details['OutcomeParser'] = $Outcome.Parser
    $Step.Details['OutcomeEvidence'] = $Outcome.Evidence

    switch ($Outcome.State) {
        'Clean' { $Step.Status = 'Success'; $Step.Message = 'Resultado confirmado: no se detecto corrupcion.' }
        'Repairable' { $Step.Status = 'Warning'; $Step.Message = 'Se detecto una condicion reparable.' }
        'Repaired' { $Step.Status = 'Success'; $Step.Message = 'La herramienta informo reparacion completada.' }
        'Unrepaired' { $Step.Status = 'Warning'; $Step.Message = 'La herramienta no pudo reparar todo; requiere intervencion.' }
        'Unrepairable' { $Step.Status = 'Failed'; $Step.Message = 'La herramienta informo una condicion no reparable.' }
        'Unknown' { $Step.Status = 'Warning'; $Step.Message = 'La salida no permite confirmar un resultado; no se asume exito.' }
        'Failed' { $Step.Status = 'Failed'; $Step.Message = 'La operacion fallo o no pudo ejecutarse.' }
    }
    Save-SupportToolkitManifest -Session $Session
    return $Outcome
}

function Get-SupportToolkitOutcomeExitCode {
    param($Outcome)
    switch ($Outcome.State) {
        { $_ -in @('Clean','Repaired') } { return $exitCodes.Success }
        { $_ -in @('Repairable','Unrepaired','Unknown') } { return $exitCodes.PartialSuccess }
        default { return $exitCodes.Failure }
    }
}

function Invoke-FullSafeRepairAction {
    param($Session)
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Fase 1: contexto y diagnostico. No se ejecutan reparaciones preventivas.'
    $contextCodes = @((Invoke-SystemInfoAction -Session $Session), (Invoke-HealthReportAction -Session $Session), (Invoke-EventLogExportAction -Session $Session))
    $contextIncomplete = @($contextCodes | Where-Object { $_ -ne $exitCodes.Success }).Count -gt 0
    if ($contextIncomplete) { Add-SupportToolkitRecommendation -Session $Session -Message 'Parte del contexto de soporte no pudo recolectarse; el resultado final no sera exito total.' }

    $chkdsk = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Diagnostico CHKDSK solo lectura' -FilePath (Join-Path $script:ToolkitSystemDirectory 'chkdsk.exe') -ArgumentList @($script:ToolkitSystemVolume) -SuccessExitCodes @(0,1,2)
    $chkdskCode = Set-SupportToolkitChkdskOutcome -Session $Session -Step $chkdsk
    $sfcPath = Join-Path $script:ToolkitSystemDirectory 'sfc.exe'
    $sfcVerify = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Diagnostico SFC VerifyOnly' -FilePath $sfcPath -ArgumentList @('/verifyonly') -SuccessExitCodes @(0,3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
    $sfcOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $sfcVerify -Outcome (Get-SfcOutcome -Step $sfcVerify -Mode Verify)
    if (Test-SupportToolkitMissingExecutable $sfcVerify) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $sfcVerify -Message 'SFC VerifyOnly requiere reinicio; FullSafe detiene el diagnostico de componentes.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar DISM/SFC.') {
        return $exitCodes.RebootRequired
    }
    $dismPath = Join-Path $script:ToolkitSystemDirectory 'Dism.exe'
    $dismCheck = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Diagnostico DISM CheckHealth' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/CheckHealth','/NoRestart','/English') -SuccessExitCodes @(0,3010)
    $dismCheckOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $dismCheck -Outcome (Get-DismOutcome -Step $dismCheck -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $dismCheck) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $dismCheck -Message 'DISM CheckHealth requiere reinicio; FullSafe no inicia ScanHealth ni reparaciones.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar DISM/SFC.') {
        return $exitCodes.RebootRequired
    }
    $dismScan = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Diagnostico DISM ScanHealth' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/ScanHealth','/NoRestart','/English') -SuccessExitCodes @(0,3010)
    $dismScanOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $dismScan -Outcome (Get-DismOutcome -Step $dismScan -Mode Diagnostic)
    if (Test-SupportToolkitMissingExecutable $dismScan) { return $exitCodes.InvalidRequest }
    if (Set-SupportToolkitRestartPending -Session $Session -Step $dismScan -Message 'DISM ScanHealth requiere reinicio; FullSafe no inicia reparaciones.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar DISM/SFC.') {
        return $exitCodes.RebootRequired
    }

    if ($chkdskCode -eq $exitCodes.InvalidRequest) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -ExitCode $exitCodes.InvalidRequest -Message 'Falta una herramienta requerida; no se repara.')
        return $exitCodes.InvalidRequest
    }
    $componentOutcomes = @($sfcOutcome, $dismCheckOutcome, $dismScanOutcome)
    if (@($componentOutcomes | Where-Object { $_.State -eq 'Unrepairable' }).Count -gt 0) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -ExitCode 1 -Message 'DISM/SFC informo una condicion no reparable; se requiere una estrategia de recuperacion distinta.')
        return $exitCodes.Failure
    }
    if (@($componentOutcomes | Where-Object { $_.State -eq 'Failed' }).Count -gt 0 -or $chkdskCode -eq $exitCodes.Failure) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -ExitCode 1 -Message 'Un diagnostico fallo; no se inicia una reparacion sin evidencia confiable.')
        return $exitCodes.Failure
    }
    if ($chkdskCode -ne $exitCodes.Success) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -ExitCode $chkdskCode -Message 'CHKDSK no aporto evidencia Clean; se bloquean DISM/SFC con escritura hasta revisar disco, backup y SMART.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'Resuelva primero la advertencia de filesystem/disco. FullSafe no modifica componentes sobre una base de almacenamiento incierta.'
        return $chkdskCode
    }
    if (@($componentOutcomes | Where-Object { $_.State -in @('Unknown','Unrepaired') }).Count -gt 0) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -Message 'Resultado diagnostico desconocido/no resuelto; no se asume salud ni se repara automaticamente.' -Details @{ Outcomes = @($componentOutcomes.State) })
        return $exitCodes.PartialSuccess
    }

    if ($dismCheckOutcome.State -eq 'Repairable' -and $dismScanOutcome.State -eq 'Clean') {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -Message 'CheckHealth y ScanHealth dieron estados incompatibles; no se repara sobre evidencia contradictoria.' -Details @{ CheckHealth = $dismCheckOutcome.State; ScanHealth = $dismScanOutcome.State })
        return $exitCodes.PartialSuccess
    }

    $sfcNeedsRepair = ($sfcOutcome.State -eq 'Repairable')
    $dismNeedsRepair = ($dismScanOutcome.State -eq 'Repairable')
    if (-not $sfcNeedsRepair -and -not $dismNeedsRepair) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Skipped -Message 'SFC y DISM aportan evidencia positiva Clean; no corresponde reparar.' -Details @{ Outcomes = @($componentOutcomes.State) })
        if ($contextIncomplete) { return $exitCodes.PartialSuccess }
        return $exitCodes.Success
    }

    $plan = New-Object Collections.Generic.List[string]
    if ($dismNeedsRepair) { $plan.Add('DISM RestoreHealth + ScanHealth') }
    if ($sfcNeedsRepair) { $plan.Add('SFC ScanNow + VerifyOnly') }
    elseif ($dismNeedsRepair) { $plan.Add('SFC VerifyOnly y ScanNow solo si aparece evidencia Repairable') }
    $planText = $plan -join '; '
    Write-SupportToolkitMessage -Session $Session -Level WARN -Message ("Existe evidencia positiva. Plan minimo: {0}." -f $planText)
    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt ("¿Ejecutar el plan dirigido por evidencia: {0}?" -f $planText) -Risk 'Solo se modifican los componentes marcados Repairable; cada postcondicion se registra.' -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Fase de reparacion' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Habia evidencia reparable, pero el operador no autorizo cambios.')
        return $exitCodes.Cancelled
    }

    $repairOutcomes = New-Object Collections.ArrayList
    $dismPostOutcome = $null
    if ($dismNeedsRepair) {
        Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Fase 2: DISM RestoreHealth y ScanHealth post-reparacion.'
        $dismRepair = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Reparacion DISM RestoreHealth' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/RestoreHealth','/NoRestart','/English') -SuccessExitCodes @(0,3010)
        $dismRepairOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $dismRepair -Outcome (Get-DismOutcome -Step $dismRepair -Mode Repair)
        if (Test-SupportToolkitMissingExecutable $dismRepair) { return $exitCodes.InvalidRequest }
        if (Set-SupportToolkitRestartPending -Session $Session -Step $dismRepair -Message 'DISM requiere reinicio; el outcome queda pendiente de verificacion posterior.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar DISM/SFC.') {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'Postcondiciones pendientes' -Status Skipped -ExitCode 3010 -Message 'DISM requiere reinicio; no se ejecuta SFC antes de estabilizar el almacen.')
            return $exitCodes.RebootRequired
        }
        if ($dismRepairOutcome.State -in @('Failed','Unrepairable')) { return $exitCodes.Failure }
        [void]$repairOutcomes.Add($dismRepairOutcome)

        $dismPost = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'DISM ScanHealth post-reparacion' -FilePath $dismPath -ArgumentList @('/Online','/Cleanup-Image','/ScanHealth','/NoRestart','/English') -SuccessExitCodes @(0,3010)
        $dismPostOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $dismPost -Outcome (Get-DismOutcome -Step $dismPost -Mode Diagnostic)
        if (Test-SupportToolkitMissingExecutable $dismPost) { return $exitCodes.InvalidRequest }
        if (Set-SupportToolkitRestartPending -Session $Session -Step $dismPost -Message 'La postcondicion DISM requiere reinicio; SFC queda bloqueado hasta estabilizar el almacen.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar DISM/SFC.') {
            return $exitCodes.RebootRequired
        }
        if ($dismPostOutcome.State -in @('Failed','Unrepairable')) { return $exitCodes.Failure }
        if ($dismPostOutcome.State -ne 'Clean') {
            Add-SupportToolkitRecommendation -Session $Session -Message 'La postcondicion DISM no es Clean; se omite SFC para no encadenar una reparacion no verificada.'
            return $exitCodes.PartialSuccess
        }
    }
    else {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Reparacion DISM RestoreHealth' -Status Skipped -Message 'ScanHealth aporto evidencia Clean; no se modifica el almacen de componentes.')
    }

    if ($dismNeedsRepair -and -not $sfcNeedsRepair) {
        Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'SFC estaba Clean; se repite VerifyOnly despues de reparar el almacen.'
        $sfcAfterDism = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC VerifyOnly post-DISM' -FilePath $sfcPath -ArgumentList @('/verifyonly') -SuccessExitCodes @(0,3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
        $sfcAfterDismOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $sfcAfterDism -Outcome (Get-SfcOutcome -Step $sfcAfterDism -Mode Verify)
        if (Test-SupportToolkitMissingExecutable $sfcAfterDism) { return $exitCodes.InvalidRequest }
        if (Set-SupportToolkitRestartPending -Session $Session -Step $sfcAfterDism -Message 'SFC VerifyOnly post-DISM requiere reinicio; la postcondicion queda pendiente.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar SFC.') {
            return $exitCodes.RebootRequired
        }
        switch ($sfcAfterDismOutcome.State) {
            'Clean' { }
            'Repairable' {
                $sfcNeedsRepair = $true
                Write-SupportToolkitMessage -Session $Session -Level WARN -Message 'VerifyOnly post-DISM aporto evidencia Repairable; se habilita SFC ScanNow.'
            }
            { $_ -in @('Unknown','Unrepaired') } {
                Add-SupportToolkitRecommendation -Session $Session -Message 'SFC post-DISM no fue concluyente; no se inicia ScanNow sin evidencia Repairable.'
                return $exitCodes.PartialSuccess
            }
            default { return $exitCodes.Failure }
        }
    }

    $sfcPostOutcome = $null
    if ($sfcNeedsRepair) {
        Write-SupportToolkitMessage -Session $Session -Level INFO -Message 'Fase 3: SFC ScanNow y VerifyOnly post-reparacion.'
        $sfcRepair = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Reparacion SFC ScanNow' -FilePath $sfcPath -ArgumentList @('/scannow') -SuccessExitCodes @(0,3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
        $sfcRepairOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $sfcRepair -Outcome (Get-SfcOutcome -Step $sfcRepair -Mode Repair)
        if (Test-SupportToolkitMissingExecutable $sfcRepair) { return $exitCodes.InvalidRequest }
        if (Set-SupportToolkitRestartPending -Session $Session -Step $sfcRepair -Message 'SFC requiere reinicio; el outcome queda pendiente de verificacion posterior.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar SFC.') {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'SFC VerifyOnly post-reparacion' -Status Skipped -ExitCode 3010 -Message 'SFC requiere reinicio antes de verificar la postcondicion.')
            return $exitCodes.RebootRequired
        }
        if ($sfcRepairOutcome.State -in @('Failed','Unrepairable')) { return $exitCodes.Failure }
        [void]$repairOutcomes.Add($sfcRepairOutcome)

        $sfcPost = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'SFC VerifyOnly post-reparacion' -FilePath $sfcPath -ArgumentList @('/verifyonly') -SuccessExitCodes @(0,3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
        $sfcPostOutcome = Set-SupportToolkitStepOutcome -Session $Session -Step $sfcPost -Outcome (Get-SfcOutcome -Step $sfcPost -Mode Verify)
        if (Test-SupportToolkitMissingExecutable $sfcPost) { return $exitCodes.InvalidRequest }
        if (Set-SupportToolkitRestartPending -Session $Session -Step $sfcPost -Message 'La postcondicion SFC requiere reinicio; su verificacion queda pendiente.' -Recommendation 'Reinicie y ejecute una nueva sesion FullSafeRepair para verificar SFC.') {
            return $exitCodes.RebootRequired
        }
        if ($sfcPostOutcome.State -in @('Failed','Unrepairable')) { return $exitCodes.Failure }
        if ($sfcPostOutcome.State -ne 'Clean') {
            Add-SupportToolkitRecommendation -Session $Session -Message 'SFC no pudo demostrar una postcondicion Clean; no se informa reparacion completa.'
            return $exitCodes.PartialSuccess
        }
    }
    else {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Reparacion SFC ScanNow' -Status Skipped -Message 'VerifyOnly se mantuvo Clean; no se modifican archivos protegidos.')
    }

    $repairOutputsPositive = (@($repairOutcomes | Where-Object { $_.State -notin @('Clean','Repaired') }).Count -eq 0)
    if (-not $repairOutputsPositive) {
        Add-SupportToolkitRecommendation -Session $Session -Message 'Las postcondiciones son Clean, pero alguna salida de reparacion fue desconocida/no concluyente; se conserva estado parcial.'
        return $exitCodes.PartialSuccess
    }
    [void](Add-SupportToolkitStepResult -Session $Session -Name 'Postcondicion final de componentes' -Status Success -Message 'Cada componente modificado termino con una postcondicion Clean; los componentes sanos fueron omitidos.' -Details @{
        DismPostOutcome = $(if ($null -ne $dismPostOutcome) { $dismPostOutcome.State } else { 'SkippedClean' })
        SfcPostOutcome = $(if ($null -ne $sfcPostOutcome) { $sfcPostOutcome.State } else { 'SkippedClean' })
    })
    if ($contextIncomplete) { return $exitCodes.PartialSuccess }
    return $exitCodes.Success
}
function Get-SupportToolkitWingetPath {
    [CmdletBinding()]
    param()

    $localAppData = [Environment]::GetFolderPath([Environment+SpecialFolder]::LocalApplicationData)
    if (-not [string]::IsNullOrWhiteSpace($localAppData)) {
        $windowsAppsWinget = Join-Path $localAppData 'Microsoft\WindowsApps\winget.exe'
        if (Test-Path -LiteralPath $windowsAppsWinget -PathType Leaf) {
            return $windowsAppsWinget
        }
    }

    $cmd = Get-Command 'winget.exe' -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source -PathType Leaf)) {
        return $cmd.Source
    }
    return $null
}

function Get-SupportToolkitDockerPaths {
    [CmdletBinding()]
    param()

    $programFiles = [Environment]::GetFolderPath([Environment+SpecialFolder]::ProgramFiles)
    $dockerCli = $null
    $cmd = Get-Command 'docker.exe' -ErrorAction SilentlyContinue
    if ($cmd -and $cmd.Source -and (Test-Path -LiteralPath $cmd.Source -PathType Leaf)) {
        $dockerCli = $cmd.Source
    }
    elseif (-not [string]::IsNullOrWhiteSpace($programFiles)) {
        $defaultCli = Join-Path $programFiles 'Docker\Docker\resources\bin\docker.exe'
        if (Test-Path -LiteralPath $defaultCli -PathType Leaf) {
            $dockerCli = $defaultCli
        }
    }

    $dockerDesktop = $null
    if (-not [string]::IsNullOrWhiteSpace($programFiles)) {
        $defaultDesktop = Join-Path $programFiles 'Docker\Docker\Docker Desktop.exe'
        if (Test-Path -LiteralPath $defaultDesktop -PathType Leaf) {
            $dockerDesktop = $defaultDesktop
        }
    }

    return [pscustomobject]@{
        DockerCliPath     = $dockerCli
        DockerDesktopPath = $dockerDesktop
        IsInstalled       = ($null -ne $dockerCli -or $null -ne $dockerDesktop)
    }
}

function Get-DockerFeatureStates {
    [CmdletBinding()]
    param()

    $targetNames = @(
        'Microsoft-Windows-Subsystem-Linux',
        'VirtualMachinePlatform',
        'Microsoft-Hyper-V',
        'Containers'
    )
    $states = [ordered]@{}
    foreach ($name in $targetNames) {
        $states[$name] = 'Absent'
    }

    $features = @(Get-CimInstance -ClassName Win32_OptionalFeature -ErrorAction Stop | Where-Object { $targetNames -contains $_.Name })
    foreach ($feature in $features) {
        $label = switch ([int]$feature.InstallState) {
            1 { 'Enabled' }
            2 { 'Disabled' }
            3 { 'Absent' }
            default { 'Unknown' }
        }
        $states[$feature.Name] = $label
    }
    return $states
}

function Get-DockerPrerequisiteReport {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [ValidateSet('WSL2', 'HyperV')][string]$Backend = 'WSL2'
    )

    $osResult = Add-PowerShellStep -Session $Session -Name 'Docker: inspeccionar SO y compilacion' -ScriptBlock {
        $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction Stop
        $build = 0
        [void][int]::TryParse([string]$os.BuildNumber, [ref]$build)
        [pscustomobject]@{
            Caption        = $os.Caption
            Version        = $os.Version
            BuildNumber    = $build
            Is64Bit        = [Environment]::Is64BitOperatingSystem
            IsHomeEdition  = ($os.Caption -match '(?i)\bHome\b')
        }
    }

    $hwResult = Add-PowerShellStep -Session $Session -Name 'Docker: inspeccionar CPU, virtualizacion y RAM' -ScriptBlock {
        $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction Stop
        $cpu = Get-CimInstance -ClassName Win32_Processor -ErrorAction Stop | Select-Object -First 1
        $ramGb = if ($cs.TotalPhysicalMemory) { [Math]::Round(($cs.TotalPhysicalMemory / 1GB), 2) } else { 0 }
        [pscustomobject]@{
            ProcessorName                       = $cpu.Name
            HypervisorPresent                   = [bool]$cs.HypervisorPresent
            VirtualizationFirmwareEnabled       = $cpu.VirtualizationFirmwareEnabled
            SecondLevelAddressTranslation       = $cpu.SecondLevelAddressTranslationExtensions
            TotalRamGB                          = $ramGb
        }
    }

    $diskResult = Add-PowerShellStep -Session $Session -Name 'Docker: inspeccionar espacio libre en volumen del sistema' -ScriptBlock {
        $deviceId = $script:ToolkitSystemVolume.Replace("'", "''")
        $disk = Get-CimInstance -ClassName Win32_LogicalDisk -Filter ("DeviceID='{0}'" -f $deviceId) -ErrorAction Stop
        $freeGb = if ($disk -and $disk.FreeSpace) { [Math]::Round(($disk.FreeSpace / 1GB), 2) } else { 0 }
        [pscustomobject]@{
            DeviceID    = $script:ToolkitSystemVolume
            FreeSpaceGB = $freeGb
        }
    }

    $featuresResult = Add-PowerShellStep -Session $Session -Name 'Docker: inspeccionar caracteristicas de Windows' -ScriptBlock {
        Get-DockerFeatureStates
    }

    $rebootResult = Add-PowerShellStep -Session $Session -Name 'Docker: verificar reinicio pendiente' -ScriptBlock {
        Test-PendingReboot
    }

    $wslExe = Join-Path $script:ToolkitSystemDirectory 'wsl.exe'
    $wslAvailable = Test-Path -LiteralPath $wslExe -PathType Leaf
    $wslStatusCode = $null
    $wslStatusText = ''
    if ($wslAvailable) {
        $wslStep = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Docker: consultar estado WSL' -FilePath $wslExe -ArgumentList @('--status') -SuccessExitCodes @(0, 50) -StandardOutputEncoding ([Text.Encoding]::Unicode)
        $wslStatusCode = [int]$wslStep.ExitCode
        $wslStatusText = Get-SupportToolkitStepText -Step $wslStep
    }

    $wingetPath = Get-SupportToolkitWingetPath
    $dockerPaths = Get-SupportToolkitDockerPaths
    $dockerService = Get-Service -Name 'com.docker.service' -ErrorAction SilentlyContinue
    $dockerUsersGroup = Get-CimInstance -ClassName Win32_Group -Filter "LocalAccount=True AND Name='docker-users'" -ErrorAction SilentlyContinue

    $blockers = New-Object Collections.Generic.List[string]
    $pendingPrep = New-Object Collections.Generic.List[string]
    $warnings = New-Object Collections.Generic.List[string]

    $osData = $osResult.Data
    $hwData = $hwResult.Data
    $diskData = $diskResult.Data
    $features = $featuresResult.Data
    $rebootData = $rebootResult.Data

    if (-not $osResult.Succeeded -or -not $hwResult.Succeeded -or -not $diskResult.Succeeded -or -not $featuresResult.Succeeded -or -not $rebootResult.Succeeded) {
        $blockers.Add('No se pudieron consultar todas las precondiciones de hardware o sistema operativo.')
    }
    else {
        if (-not $osData.Is64Bit) {
            $blockers.Add('Docker Desktop requiere Windows de 64 bits.')
        }
        if ($osData.BuildNumber -lt 19041) {
            $blockers.Add(("Compilacion de Windows ({0}) inferior a 19041 requerida para WSL2." -f $osData.BuildNumber))
        }
        if ($Backend -eq 'HyperV' -and ($osData.IsHomeEdition -or $features['Microsoft-Hyper-V'] -eq 'Absent')) {
            $blockers.Add('El backend Hyper-V no esta disponible en Windows Home; utilice backend WSL2.')
        }
        if (-not $hwData.HypervisorPresent -and $hwData.VirtualizationFirmwareEnabled -eq $false) {
            $blockers.Add('La virtualizacion por hardware (Intel VT-x / AMD-V / SVM) figura deshabilitada en BIOS/UEFI.')
        }
        elseif (-not $hwData.HypervisorPresent -and $null -eq $hwData.VirtualizationFirmwareEnabled) {
            $warnings.Add('No se pudo confirmar VirtualizationFirmwareEnabled desde CIM; verifique VT-x/AMD-V si falla el arranque de WSL2.')
        }
        if ($hwData.TotalRamGB -lt 4) {
            $blockers.Add(("RAM insuficiente ({0} GB). Docker Desktop requiere al menos 4 GB (8 GB recomendados)." -f $hwData.TotalRamGB))
        }
        elseif ($hwData.TotalRamGB -lt 8) {
            $warnings.Add(("RAM detectada: {0} GB. Se recomiendan 8 GB o mas para ejecutar contenedores comodamente." -f $hwData.TotalRamGB))
        }
        if ($diskData.FreeSpaceGB -lt 15) {
            $blockers.Add(("Espacio libre insuficiente en {0} ({1} GB). Se requieren al menos 15 GB libres." -f $diskData.DeviceID, $diskData.FreeSpaceGB))
        }
        elseif ($diskData.FreeSpaceGB -lt 25) {
            $warnings.Add(("Espacio libre acotado en {0} ({1} GB). Se recomiendan >= 25 GB para imagenes WSL2." -f $diskData.DeviceID, $diskData.FreeSpaceGB))
        }

        if ($Backend -eq 'WSL2') {
            if ($features['Microsoft-Windows-Subsystem-Linux'] -ne 'Enabled') {
                $pendingPrep.Add('Habilitar caracteristica Microsoft-Windows-Subsystem-Linux')
            }
            if ($features['VirtualMachinePlatform'] -ne 'Enabled') {
                $pendingPrep.Add('Habilitar caracteristica VirtualMachinePlatform')
            }
            if (-not $wslAvailable) {
                $blockers.Add('No se encontro wsl.exe en System32.')
            }
            elseif ($wslStatusCode -ne 0) {
                $pendingPrep.Add('Inicializar o actualizar WSL2 (wsl --set-default-version 2 / wsl --update)')
            }
        }
        else {
            if ($features['Microsoft-Hyper-V'] -ne 'Enabled') {
                $pendingPrep.Add('Habilitar caracteristica Microsoft-Hyper-V')
            }
            if ($features['Containers'] -ne 'Enabled') {
                $pendingPrep.Add('Habilitar caracteristica Containers')
            }
        }
    }

    if (-not $wingetPath -and -not $dockerPaths.IsInstalled) {
        $warnings.Add('Winget no detectado; la instalacion futura de Docker Desktop requerira instalador manual o App Installer.')
    }

    $readinessState = if ($blockers.Count -gt 0) {
        'UnsupportedOrBlocked'
    }
    elseif ($rebootData -and $rebootData.Pending) {
        'RebootPending'
    }
    elseif ($pendingPrep.Count -gt 0) {
        'NeedsWindowsPreparation'
    }
    elseif ($dockerPaths.IsInstalled) {
        'AlreadyInstalled'
    }
    else {
        'ReadyForDockerInstall'
    }

    return [pscustomobject]@{
        Backend            = $Backend
        ReadinessState     = $readinessState
        OperatingSystem    = $osData
        Hardware           = $hwData
        SystemDrive        = $diskData
        OptionalFeatures   = $features
        PendingReboot      = $rebootData
        WslAvailable       = $wslAvailable
        WslStatusCode      = $wslStatusCode
        WslStatusSummary   = $wslStatusText.Trim()
        WingetPath         = $wingetPath
        Docker             = $dockerPaths
        DockerServiceState = $(if ($dockerService) { $dockerService.Status.ToString() } else { 'NotInstalled' })
        DockerUsersGroup   = ($null -ne $dockerUsersGroup)
        Blockers           = @($blockers)
        PendingPreparation = @($pendingPrep)
        Warnings           = @($warnings)
    }
}

function Invoke-DockerCheckAction {
    param($Session)

    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Evaluando prerrequisitos de Docker (backend objetivo: {0})." -f $DockerBackend)
    $report = Get-DockerPrerequisiteReport -Session $Session -Backend $DockerBackend
    $artifact = Export-SupportToolkitJson -Session $Session -Name 'docker-prereq-report' -InputObject $report -Depth 8
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Estado de preparacion para Docker: {0}. Reporte: {1}" -f $report.ReadinessState, $artifact)

    foreach ($blocker in $report.Blockers) {
        Write-SupportToolkitMessage -Session $Session -Level ERROR -Message ("Bloqueante: {0}" -f $blocker)
    }
    foreach ($prep in $report.PendingPreparation) {
        Write-SupportToolkitMessage -Session $Session -Level WARN -Message ("Pendiente: {0}" -f $prep)
    }
    foreach ($warning in $report.Warnings) {
        Write-SupportToolkitMessage -Session $Session -Level WARN -Message $warning
    }

    switch ($report.ReadinessState) {
        'UnsupportedOrBlocked' {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Resuelva los bloqueantes (por ejemplo activar virtualizacion VT-x/AMD-V en BIOS/UEFI o liberar espacio) antes de preparar Docker.'
            return $exitCodes.InvalidRequest
        }
        'RebootPending' {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Existe un reinicio pendiente en Windows. Reinicie de forma controlada y repita 16-docker-prereq-check.bat.'
            return $exitCodes.RebootRequired
        }
        'NeedsWindowsPreparation' {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Ejecute 17-docker-setup.bat -PrepareOnly (o 17-docker-setup.bat para preparar e instalar) desde una sesion con privilegios.'
            return $exitCodes.PartialSuccess
        }
        'ReadyForDockerInstall' {
            Add-SupportToolkitRecommendation -Session $Session -Message 'El equipo cumple los prerrequisitos. Ejecute 17-docker-setup.bat cuando desee instalar Docker Desktop.'
            return $exitCodes.Success
        }
        default {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Docker ya se encuentra presente en el equipo. Verifique docker --version y la pertenencia al grupo docker-users.'
            return $exitCodes.Success
        }
    }
}

function Invoke-DockerSetupAction {
    param($Session)

    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Iniciando preparacion de Docker (backend: {0}; PrepareOnly={1})." -f $DockerBackend, [bool]$PrepareOnly)
    $before = Get-DockerPrerequisiteReport -Session $Session -Backend $DockerBackend
    [void](Export-SupportToolkitJson -Session $Session -Name 'docker-prereq-before' -InputObject $before -Depth 8)

    if ($before.ReadinessState -eq 'UnsupportedOrBlocked') {
        foreach ($blocker in $before.Blockers) {
            Write-SupportToolkitMessage -Session $Session -Level ERROR -Message ("Bloqueante: {0}" -f $blocker)
        }
        Add-SupportToolkitRecommendation -Session $Session -Message 'Corrija los requisitos bloqueantes (virtualizacion en BIOS/UEFI, arquitectura, compilacion, RAM o disco) y vuelva a ejecutar.'
        return $exitCodes.InvalidRequest
    }

    if ($before.ReadinessState -eq 'RebootPending') {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Preflight reinicio pendiente' -Status Warning -ExitCode $exitCodes.RebootRequired -Message 'Windows tiene un reinicio pendiente previo. Se detiene la preparacion hasta reiniciar.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie el equipo y ejecute nuevamente 17-docker-setup.bat.'
        return $exitCodes.RebootRequired
    }

    $requiredFeatures = if ($DockerBackend -eq 'WSL2') {
        @('Microsoft-Windows-Subsystem-Linux', 'VirtualMachinePlatform')
    }
    else {
        @('Microsoft-Hyper-V', 'Containers')
    }
    $missingFeatures = @($requiredFeatures | Where-Object { $before.OptionalFeatures[$_] -ne 'Enabled' })

    if ($missingFeatures.Count -gt 0) {
        $featureList = $missingFeatures -join ', '
        if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt ("¿Habilitar caracteristicas de Windows para Docker ({0})?" -f $featureList) -Risk 'Habilitar WSL2/VirtualMachinePlatform o Hyper-V suele requerir un reinicio del equipo antes de instalar Docker.' -Force:$Force -NonInteractive:$NonInteractive)) {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'Habilitar caracteristicas Windows' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Cancelado por el operador.')
            return $exitCodes.Cancelled
        }

        $dismPath = Join-Path $script:ToolkitSystemDirectory 'Dism.exe'
        $rebootNeeded = $false
        foreach ($featureName in $missingFeatures) {
            $step = Invoke-SupportToolkitNativeProcess -Session $Session -Name ("Habilitar {0}" -f $featureName) -FilePath $dismPath -ArgumentList @('/Online', '/Enable-Feature', ("/FeatureName:{0}" -f $featureName), '/All', '/NoRestart', '/English') -SuccessExitCodes @(0, 3010)
            if (Test-SupportToolkitMissingExecutable $step) { return $exitCodes.InvalidRequest }
            if ($step.Status -eq 'Failed') { return $exitCodes.Failure }
            if ([int]$step.ExitCode -eq $exitCodes.RebootRequired) {
                $rebootNeeded = $true
                [void](Set-SupportToolkitRestartPending -Session $Session -Step $step -Message ("{0} habilitada; requiere reinicio antes de continuar con Docker." -f $featureName) -Recommendation 'Reinicie de manera controlada y vuelva a ejecutar 17-docker-setup.bat.')
            }
        }

        $pendingAfterFeatures = Test-PendingReboot
        if ($rebootNeeded -or $pendingAfterFeatures.Pending) {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie Windows ahora para activar la plataforma de virtualizacion y luego vuelva a ejecutar 17-docker-setup.bat.'
            return $exitCodes.RebootRequired
        }
    }
    else {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Caracteristicas de Windows' -Status Success -Message ("Todas las caracteristicas requeridas para {0} ya estan habilitadas." -f $DockerBackend))
    }

    if ($DockerBackend -eq 'WSL2') {
        $wslExe = Join-Path $script:ToolkitSystemDirectory 'wsl.exe'
        if (-not (Test-Path -LiteralPath $wslExe -PathType Leaf)) {
            [void](Add-SupportToolkitStepResult -Session $Session -Name 'Configurar WSL2' -Status Failed -ExitCode $exitCodes.InvalidRequest -Message 'No se encontro wsl.exe en System32.')
            return $exitCodes.InvalidRequest
        }

        $setDefault = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Establecer WSL 2 por defecto' -FilePath $wslExe -ArgumentList @('--set-default-version', '2') -SuccessExitCodes @(0) -StandardOutputEncoding ([Text.Encoding]::Unicode)
        if ($setDefault.Status -eq 'Failed') {
            $wslUpdate = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Actualizar kernel WSL2' -FilePath $wslExe -ArgumentList @('--update') -SuccessExitCodes @(0, 3010) -StandardOutputEncoding ([Text.Encoding]::Unicode)
            if ([int]$wslUpdate.ExitCode -eq $exitCodes.RebootRequired) {
                [void](Set-SupportToolkitRestartPending -Session $Session -Step $wslUpdate -Message 'La actualizacion de WSL2 requiere reinicio.' -Recommendation 'Reinicie y vuelva a ejecutar 17-docker-setup.bat.')
                return $exitCodes.RebootRequired
            }
            if ($wslUpdate.Status -eq 'Failed') {
                Add-SupportToolkitRecommendation -Session $Session -Message 'No se pudo inicializar/actualizar WSL2 automaticamente. Verifique conectividad o ejecute wsl --update tras reiniciar.'
                return $exitCodes.PartialSuccess
            }
            $setDefaultRetry = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Reintentar WSL 2 por defecto' -FilePath $wslExe -ArgumentList @('--set-default-version', '2') -SuccessExitCodes @(0) -StandardOutputEncoding ([Text.Encoding]::Unicode)
            if ($setDefaultRetry.Status -eq 'Failed') {
                Add-SupportToolkitRecommendation -Session $Session -Message 'WSL2 actualizado pero requiere reinicio o revision manual antes de instalar Docker.'
                return $exitCodes.PartialSuccess
            }
        }
    }

    if ($PrepareOnly) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Instalar Docker Desktop' -Status Skipped -Message 'Omitido por -PrepareOnly: los prerrequisitos quedan listos para una instalacion futura.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'Equipo preparado para Docker. Cuando decida instalarlo, ejecute 17-docker-setup.bat (sin -PrepareOnly).'
        return $exitCodes.Success
    }

    if ($before.Docker.IsInstalled) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Verificar Docker existente' -Status Success -Message 'Docker Desktop / Docker CLI ya se encuentra instalado en el equipo.' -Details @{ DockerDesktopPath = $before.Docker.DockerDesktopPath; DockerCliPath = $before.Docker.DockerCliPath })
        if ($before.Docker.DockerCliPath) {
            [void](Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Verificar version de Docker CLI' -FilePath $before.Docker.DockerCliPath -ArgumentList @('--version') -SuccessExitCodes @(0))
        }
        return $exitCodes.Success
    }

    if (-not $before.WingetPath) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Localizar Winget' -Status Failed -ExitCode $exitCodes.InvalidRequest -Message 'Winget no esta disponible en este equipo. Descargue Docker Desktop manualmente desde https://www.docker.com/products/docker-desktop/.')
        Add-SupportToolkitRecommendation -Session $Session -Message 'Instale App Installer (winget) desde Microsoft Store o descargue el instalador oficial de Docker Desktop.'
        return $exitCodes.InvalidRequest
    }

    $installRisk = 'Se instalara Docker Desktop (Docker.DockerDesktop) via Winget. Requiere ~2-3 GB iniciales, puede requerir reinicio/cierre de sesion y aplica terminos de licencia comercial de Docker en empresas grandes.'
    if (-not (Confirm-SupportToolkitAction -Session $Session -Prompt '¿Instalar Docker Desktop ahora mediante Winget?' -Risk $installRisk -Force:$Force -NonInteractive:$NonInteractive)) {
        [void](Add-SupportToolkitStepResult -Session $Session -Name 'Instalar Docker Desktop' -Status Cancelled -ExitCode $exitCodes.Cancelled -Message 'Prerrequisitos listos; instalacion de Docker Desktop diferida por el operador.')
        return $exitCodes.Cancelled
    }

    $wingetStep = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Instalar Docker Desktop via Winget' -FilePath $before.WingetPath -ArgumentList @('install', '-e', '--id', 'Docker.DockerDesktop', '--accept-package-agreements', '--accept-source-agreements') -SuccessExitCodes @(0, 3010)
    if (Test-SupportToolkitMissingExecutable $wingetStep) { return $exitCodes.InvalidRequest }
    if ([int]$wingetStep.ExitCode -eq $exitCodes.RebootRequired) {
        [void](Set-SupportToolkitRestartPending -Session $Session -Step $wingetStep -Message 'La instalacion de Docker Desktop requiere reiniciar para finalizar.' -Recommendation 'Reinicie el equipo, abra Docker Desktop para aceptar terminos y verifique docker --version.')
        return $exitCodes.RebootRequired
    }
    if ($wingetStep.Status -eq 'Failed') {
        Add-SupportToolkitRecommendation -Session $Session -Message 'Winget no pudo completar la instalacion de Docker Desktop. Revise el log de salida y la conectividad.'
        return $exitCodes.Failure
    }

    $afterPaths = Get-SupportToolkitDockerPaths
    if ($afterPaths.DockerCliPath) {
        $verStep = Invoke-SupportToolkitNativeProcess -Session $Session -Name 'Verificar postcondicion Docker CLI' -FilePath $afterPaths.DockerCliPath -ArgumentList @('--version') -SuccessExitCodes @(0)
        if ($verStep.Status -eq 'Success') {
            Add-SupportToolkitRecommendation -Session $Session -Message 'Si su usuario no es administrador local, agreguelo al grupo docker-users y cierre sesion antes de iniciar Docker Desktop.'
            return $exitCodes.Success
        }
    }

    [void](Add-SupportToolkitStepResult -Session $Session -Name 'Verificar postcondicion Docker' -Status Warning -ExitCode $exitCodes.PartialSuccess -Message 'El instalador finalizo, pero Docker CLI no responde aun en esta sesion; puede requerir reinicio o abrir una nueva terminal.')
    Add-SupportToolkitRecommendation -Session $Session -Message 'Reinicie o abra una nueva sesion y verifique con 16-docker-prereq-check.bat y docker --version.'
    return $exitCodes.PartialSuccess
}

$session = $null
$resultCode = $exitCodes.Failure
try {
    $session = New-SupportToolkitSession -Action $Action -LogRoot $LogRoot
    Write-SupportToolkitMessage -Session $session -Level INFO -Message ("TecnicoPc Support Toolkit - Accion: {0}" -f $Action)

    $resultCode = switch ($Action) {
        'SystemInfo' { Invoke-SystemInfoAction -Session $session }
        'HealthReport' { Invoke-HealthReportAction -Session $session }
        'DiskCheckReadOnly' { Invoke-DiskCheckReadOnlyAction -Session $session }
        'SfcVerify' { Invoke-SfcVerifyAction -Session $session }
        'DismScan' { Invoke-DismScanAction -Session $session }
        'SfcRepair' { Invoke-SfcRepairAction -Session $session }
        'DismRestoreHealth' { Invoke-DismRestoreHealthAction -Session $session }
        'WindowsUpdateRepair' { Invoke-WindowsUpdateRepairAction -Session $session }
        'DefenderScan' { Invoke-DefenderScanAction -Session $session }
        'TempCleanSafe' { Invoke-TempCleanSafeAction -Session $session }
        'StartupDiagnostics' { Invoke-StartupDiagnosticsAction -Session $session }
        'EventLogExport' { Invoke-EventLogExportAction -Session $session }
        'DiskRepairScheduled' { Invoke-DiskRepairScheduledAction -Session $session }
        'RamTest' { Invoke-RamTestAction -Session $session }
        'FullSafeRepair' { Invoke-FullSafeRepairAction -Session $session }
        'DockerCheck' { Invoke-DockerCheckAction -Session $session }
        'DockerSetup' { Invoke-DockerSetupAction -Session $session }
        default { $exitCodes.InvalidRequest }
    }
}
catch {
    if ($session) {
        Write-SupportToolkitMessage -Session $session -Level ERROR -Message ("Fallo no controlado: {0}" -f $_.Exception.Message)
        [void](Add-SupportToolkitStepResult -Session $session -Name 'Fallo no controlado' -Status Failed -ExitCode 1 -Message $_.Exception.Message)
    }
    else {
        Write-Host ("[ERROR] No se pudo iniciar la sesion: {0}" -f $_.Exception.Message) -ForegroundColor Red
    }
    $resultCode = $exitCodes.Failure
}
finally {
    if ($session) {
        $resultCode = Complete-SupportToolkitSession -Session $session -ExitCode ([int]$resultCode)
    }
}

exit ([int]$resultCode)
