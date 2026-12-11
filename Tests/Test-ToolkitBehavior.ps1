#requires -Version 5.1

<#
.SYNOPSIS
    Valida decisiones del dispatcher con dobles de prueba, sin ejecutar herramientas de Windows.

.DESCRIPTION
    Extrae por AST las funciones de reparacion del motor core y reemplaza todas
    sus dependencias externas por mocks en memoria. Comprueba que FullSafe y la
    accion DISM directa apliquen el cambio minimo justificado por evidencia.

    No importa el dispatcher completo, no inicia SFC, DISM, CHKDSK ni ningun
    otro comando del sistema y no crea sesiones bajo logs.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$corePath = Join-Path $projectRoot 'PowerShell\Invoke-SupportToolkit.ps1'
$failures = New-Object Collections.Generic.List[string]
$checks = 0

function Add-TestResult {
    param(
        [Parameter(Mandatory = $true)][bool]$Succeeded,
        [Parameter(Mandatory = $true)][string]$Message,
        [string]$Details
    )
    $script:checks++
    if ($Succeeded) {
        Write-Host ("[OK] {0}" -f $Message) -ForegroundColor Green
        return
    }
    [void]$script:failures.Add($Message)
    Write-Host ("[FAIL] {0}" -f $Message) -ForegroundColor Red
    if ($Details) { Write-Host ("       {0}" -f $Details) -ForegroundColor Red }
}

function Get-FunctionText {
    param([Parameter(Mandatory = $true)][string]$Name)
    $tokens = $null
    $parseErrors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($corePath, [ref]$tokens, [ref]$parseErrors)
    if ($parseErrors.Count -gt 0) {
        throw ("El motor core no parsea: {0}" -f (($parseErrors | ForEach-Object { $_.Message }) -join '; '))
    }
    $functionAst = @($ast.FindAll({
        param($node)
        $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -eq $Name
    }, $true))
    if ($functionAst.Count -ne 1) { throw ("Se esperaba exactamente una funcion {0}; encontradas: {1}." -f $Name, $functionAst.Count) }
    return $functionAst[0].Extent.Text
}

$exitCodes = [pscustomobject]@{
    Success = 0
    Failure = 1
    InvalidRequest = 2
    Cancelled = 3
    PartialSuccess = 4
    ElevationRequired = 5
    RebootRequired = 3010
}
$script:ToolkitSystemDirectory = 'C:\Windows\System32'
$script:ToolkitSystemVolume = 'C:'
$Force = $true
$NonInteractive = $false
$PrepareOnly = $false
$DockerBackend = 'WSL2'
$script:scenario = $null
$script:nativeCalls = New-Object Collections.Generic.List[string]
$script:stepResults = New-Object Collections.Generic.List[object]
$script:recommendations = New-Object Collections.Generic.List[string]

function New-TestOutcome {
    param([string]$State)
    return [pscustomobject]@{ State = $State; Parser = 'Mock'; Evidence = ("MOCK_{0}" -f $State.ToUpperInvariant()) }
}

function Set-TestScenario {
    param(
        [Parameter(Mandatory = $true)][hashtable]$Outcomes,
        [hashtable]$ExitCodes = @{},
        [int]$ChkdskCode = 0,
        [bool]$Confirm = $true,
        [int[]]$ContextCodes = @(0, 0, 0)
    )
    $script:scenario = [pscustomobject]@{
        Outcomes = $Outcomes
        ExitCodes = $ExitCodes
        ChkdskCode = $ChkdskCode
        Confirm = $Confirm
        ContextCodes = $ContextCodes
        ContextIndex = 0
    }
    $script:nativeCalls.Clear()
    $script:stepResults.Clear()
    $script:recommendations.Clear()
}

function Get-NextContextCode {
    $index = [int]$script:scenario.ContextIndex
    $script:scenario.ContextIndex = $index + 1
    if ($index -ge $script:scenario.ContextCodes.Count) { return 0 }
    return [int]$script:scenario.ContextCodes[$index]
}

function Invoke-SystemInfoAction { param($Session) return Get-NextContextCode }
function Invoke-HealthReportAction { param($Session) return Get-NextContextCode }
function Invoke-EventLogExportAction { param($Session) return Get-NextContextCode }

function Invoke-SupportToolkitNativeProcess {
    param($Session, [string]$Name, [string]$FilePath, [string[]]$ArgumentList, [int[]]$SuccessExitCodes)
    [void]$script:nativeCalls.Add($Name)
    $nativeExit = 0
    if ($script:scenario.ExitCodes.ContainsKey($Name)) { $nativeExit = [int]$script:scenario.ExitCodes[$Name] }
    return [pscustomobject]@{
        Name = $Name
        ExitCode = $nativeExit
        Status = $(if ($nativeExit -in @(0, 3010)) { 'Success' } else { 'Failed' })
        Message = ''
        Details = @{}
    }
}

function Get-MockOutcomeForStep {
    param($Step)
    if (-not $script:scenario.Outcomes.ContainsKey($Step.Name)) {
        throw ("El escenario no definio outcome para: {0}" -f $Step.Name)
    }
    return New-TestOutcome -State ([string]$script:scenario.Outcomes[$Step.Name])
}

function Get-SfcOutcome { param($Step, [string]$Mode) return Get-MockOutcomeForStep -Step $Step }
function Get-DismOutcome { param($Step, [string]$Mode) return Get-MockOutcomeForStep -Step $Step }
function Set-SupportToolkitStepOutcome { param($Session, $Step, $Outcome) return $Outcome }
function Set-SupportToolkitChkdskOutcome { param($Session, $Step) return [int]$script:scenario.ChkdskCode }
function Test-SupportToolkitMissingExecutable { param($Step) return $false }
function Set-SupportToolkitRestartPending { param($Session, $Step, [string]$Message, [string]$Recommendation) return ($Step.ExitCode -eq 3010) }
function Confirm-SupportToolkitAction { param($Session, [string]$Prompt, [string]$Risk, [switch]$Force, [switch]$NonInteractive) return [bool]$script:scenario.Confirm }
function Save-SupportToolkitManifest { param($Session) }
function Export-SupportToolkitJson { param($Session, [string]$Name, $InputObject, [int]$Depth = 6) return 'mock.json' }
function Write-SupportToolkitMessage { param($Session, [string]$Level, [string]$Message) }
function Test-PendingReboot { return [pscustomobject]@{ Pending = [bool]$script:scenario.PendingRebootAfter; Reasons = @() } }
function Get-SupportToolkitDockerPaths { return $script:scenario.DockerAfter }
function Get-DockerPrerequisiteReport { param($Session, [string]$Backend) return $script:scenario.DockerReport }
function Add-SupportToolkitRecommendation {
    param($Session, [string]$Message)
    [void]$script:recommendations.Add($Message)
}
function Add-SupportToolkitStepResult {
    param($Session, [string]$Name, [string]$Status, [int]$ExitCode = 0, [string]$Message, [hashtable]$Details)
    $step = [pscustomobject]@{ Name = $Name; Status = $Status; ExitCode = $ExitCode; Message = $Message; Details = $Details }
    [void]$script:stepResults.Add($step)
    return $step
}
function Get-SupportToolkitOutcomeExitCode {
    param($Outcome)
    switch ($Outcome.State) {
        'Clean' { return 0 }
        'Repaired' { return 0 }
        'Repairable' { return 4 }
        'Unknown' { return 4 }
        'Unrepaired' { return 4 }
        default { return 1 }
    }
}

function Assert-ResultCode {
    param([string]$Case, [int]$Actual, [int]$Expected)
    Add-TestResult -Succeeded ($Actual -eq $Expected) -Message ("{0}: codigo {1}" -f $Case, $Expected) -Details ("Actual={0}" -f $Actual)
}

function Assert-NativeSequence {
    param([string]$Case, [string[]]$Expected)
    $actualText = @($script:nativeCalls) -join ' | '
    $expectedText = @($Expected) -join ' | '
    Add-TestResult -Succeeded ($actualText -ceq $expectedText) -Message ("{0}: secuencia nativa minima" -f $Case) -Details ("Esperada=[{0}] Actual=[{1}]" -f $expectedText, $actualText)
}

try {
    Invoke-Expression (Get-FunctionText -Name 'Invoke-FullSafeRepairAction')
    Invoke-Expression (Get-FunctionText -Name 'Invoke-DismRestoreHealthAction')
    Invoke-Expression (Get-FunctionText -Name 'Invoke-DockerCheckAction')
    Invoke-Expression (Get-FunctionText -Name 'Invoke-DockerSetupAction')

    $baseDiagnostics = @(
        'Diagnostico CHKDSK solo lectura',
        'Diagnostico SFC VerifyOnly',
        'Diagnostico DISM CheckHealth',
        'Diagnostico DISM ScanHealth'
    )

    $case = 'FullSafe solo SFC Repairable'
    Set-TestScenario -Outcomes @{
        'Diagnostico SFC VerifyOnly' = 'Repairable'
        'Diagnostico DISM CheckHealth' = 'Clean'
        'Diagnostico DISM ScanHealth' = 'Clean'
        'Reparacion SFC ScanNow' = 'Repaired'
        'SFC VerifyOnly post-reparacion' = 'Clean'
    }
    $actual = Invoke-FullSafeRepairAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected ($baseDiagnostics + @('Reparacion SFC ScanNow', 'SFC VerifyOnly post-reparacion'))

    $case = 'FullSafe solo DISM Repairable'
    Set-TestScenario -Outcomes @{
        'Diagnostico SFC VerifyOnly' = 'Clean'
        'Diagnostico DISM CheckHealth' = 'Clean'
        'Diagnostico DISM ScanHealth' = 'Repairable'
        'Reparacion DISM RestoreHealth' = 'Repaired'
        'DISM ScanHealth post-reparacion' = 'Clean'
        'SFC VerifyOnly post-DISM' = 'Clean'
    }
    $actual = Invoke-FullSafeRepairAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected ($baseDiagnostics + @('Reparacion DISM RestoreHealth', 'DISM ScanHealth post-reparacion', 'SFC VerifyOnly post-DISM'))

    $case = 'FullSafe DISM y SFC Repairable'
    Set-TestScenario -Outcomes @{
        'Diagnostico SFC VerifyOnly' = 'Repairable'
        'Diagnostico DISM CheckHealth' = 'Clean'
        'Diagnostico DISM ScanHealth' = 'Repairable'
        'Reparacion DISM RestoreHealth' = 'Repaired'
        'DISM ScanHealth post-reparacion' = 'Clean'
        'Reparacion SFC ScanNow' = 'Repaired'
        'SFC VerifyOnly post-reparacion' = 'Clean'
    }
    $actual = Invoke-FullSafeRepairAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected ($baseDiagnostics + @('Reparacion DISM RestoreHealth', 'DISM ScanHealth post-reparacion', 'Reparacion SFC ScanNow', 'SFC VerifyOnly post-reparacion'))

    $case = 'FullSafe evidencia DISM contradictoria'
    Set-TestScenario -Outcomes @{
        'Diagnostico SFC VerifyOnly' = 'Clean'
        'Diagnostico DISM CheckHealth' = 'Repairable'
        'Diagnostico DISM ScanHealth' = 'Clean'
    }
    $actual = Invoke-FullSafeRepairAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 4
    Assert-NativeSequence -Case $case -Expected $baseDiagnostics

    $case = 'FullSafe 3010 domina y corta reparaciones'
    Set-TestScenario -Outcomes @{
        'Diagnostico SFC VerifyOnly' = 'Repairable'
        'Diagnostico DISM CheckHealth' = 'Clean'
        'Diagnostico DISM ScanHealth' = 'Repairable'
        'Reparacion DISM RestoreHealth' = 'Unknown'
    } -ExitCodes @{ 'Reparacion DISM RestoreHealth' = 3010 }
    $actual = Invoke-FullSafeRepairAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 3010
    Assert-NativeSequence -Case $case -Expected ($baseDiagnostics + @('Reparacion DISM RestoreHealth'))

    $case = 'DISM directo contradictorio no repara'
    Set-TestScenario -Outcomes @{
        'DISM CheckHealth pre-reparacion' = 'Repairable'
        'DISM ScanHealth pre-reparacion' = 'Clean'
    }
    $actual = Invoke-DismRestoreHealthAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 4
    Assert-NativeSequence -Case $case -Expected @('DISM CheckHealth pre-reparacion', 'DISM ScanHealth pre-reparacion')

    $case = 'DISM directo Clean no repara'
    Set-TestScenario -Outcomes @{
        'DISM CheckHealth pre-reparacion' = 'Clean'
        'DISM ScanHealth pre-reparacion' = 'Clean'
    }
    $actual = Invoke-DismRestoreHealthAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected @('DISM CheckHealth pre-reparacion', 'DISM ScanHealth pre-reparacion')

    $case = 'DISM directo ScanHealth Repairable'
    Set-TestScenario -Outcomes @{
        'DISM CheckHealth pre-reparacion' = 'Clean'
        'DISM ScanHealth pre-reparacion' = 'Repairable'
        'DISM RestoreHealth' = 'Repaired'
        'DISM ScanHealth post-reparacion' = 'Clean'
    }
    $actual = Invoke-DismRestoreHealthAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected @('DISM CheckHealth pre-reparacion', 'DISM ScanHealth pre-reparacion', 'DISM RestoreHealth', 'DISM ScanHealth post-reparacion')

    $case = 'DockerCheck bloqueado por BIOS/HW retorna 2'
    Set-TestScenario -Outcomes @{}
    $script:scenario | Add-Member -NotePropertyName DockerReport -NotePropertyValue ([pscustomobject]@{
        Backend = 'WSL2'
        ReadinessState = 'UnsupportedOrBlocked'
        Blockers = @('VT-x deshabilitado')
        PendingPreparation = @()
        Warnings = @()
        OptionalFeatures = @{ 'Microsoft-Windows-Subsystem-Linux' = 'Disabled'; 'VirtualMachinePlatform' = 'Disabled' }
        WingetPath = 'C:\mock\winget.exe'
        Docker = [pscustomobject]@{ IsInstalled = $false; DockerCliPath = $null; DockerDesktopPath = $null }
    })
    $actual = Invoke-DockerCheckAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 2

    $case = 'DockerCheck necesita preparacion retorna 4'
    Set-TestScenario -Outcomes @{}
    $script:scenario | Add-Member -NotePropertyName DockerReport -NotePropertyValue ([pscustomobject]@{
        Backend = 'WSL2'
        ReadinessState = 'NeedsWindowsPreparation'
        Blockers = @()
        PendingPreparation = @('Habilitar WSL')
        Warnings = @()
        OptionalFeatures = @{ 'Microsoft-Windows-Subsystem-Linux' = 'Disabled'; 'VirtualMachinePlatform' = 'Disabled' }
        WingetPath = 'C:\mock\winget.exe'
        Docker = [pscustomobject]@{ IsInstalled = $false; DockerCliPath = $null; DockerDesktopPath = $null }
    })
    $actual = Invoke-DockerCheckAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 4

    $case = 'DockerSetup habilita features con 3010 y detiene antes de instalar'
    Set-TestScenario -Outcomes @{} -ExitCodes @{ 'Habilitar Microsoft-Windows-Subsystem-Linux' = 3010; 'Habilitar VirtualMachinePlatform' = 3010 }
    $script:scenario | Add-Member -NotePropertyName PendingRebootAfter -NotePropertyValue $true
    $script:scenario | Add-Member -NotePropertyName DockerReport -NotePropertyValue ([pscustomobject]@{
        Backend = 'WSL2'
        ReadinessState = 'NeedsWindowsPreparation'
        Blockers = @()
        PendingPreparation = @('Habilitar WSL')
        Warnings = @()
        OptionalFeatures = @{ 'Microsoft-Windows-Subsystem-Linux' = 'Disabled'; 'VirtualMachinePlatform' = 'Disabled' }
        WingetPath = 'C:\mock\winget.exe'
        Docker = [pscustomobject]@{ IsInstalled = $false; DockerCliPath = $null; DockerDesktopPath = $null }
    })
    $actual = Invoke-DockerSetupAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 3010
    Assert-NativeSequence -Case $case -Expected @('Habilitar Microsoft-Windows-Subsystem-Linux', 'Habilitar VirtualMachinePlatform')

    $case = 'DockerSetup PrepareOnly omite Winget tras preparar WSL2'
    $PrepareOnly = $true
    Set-TestScenario -Outcomes @{}
    $script:scenario | Add-Member -NotePropertyName PendingRebootAfter -NotePropertyValue $false
    $script:scenario | Add-Member -NotePropertyName DockerReport -NotePropertyValue ([pscustomobject]@{
        Backend = 'WSL2'
        ReadinessState = 'ReadyForDockerInstall'
        Blockers = @()
        PendingPreparation = @()
        Warnings = @()
        OptionalFeatures = @{ 'Microsoft-Windows-Subsystem-Linux' = 'Enabled'; 'VirtualMachinePlatform' = 'Enabled' }
        WingetPath = 'C:\mock\winget.exe'
        Docker = [pscustomobject]@{ IsInstalled = $false; DockerCliPath = $null; DockerDesktopPath = $null }
    })
    $actual = Invoke-DockerSetupAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected @('Establecer WSL 2 por defecto')
    $PrepareOnly = $false

    $case = 'DockerSetup completo instala Docker via Winget y verifica CLI'
    Set-TestScenario -Outcomes @{}
    $script:scenario | Add-Member -NotePropertyName PendingRebootAfter -NotePropertyValue $false
    $script:scenario | Add-Member -NotePropertyName DockerAfter -NotePropertyValue ([pscustomobject]@{ IsInstalled = $true; DockerCliPath = 'C:\mock\docker.exe'; DockerDesktopPath = 'C:\mock\Docker Desktop.exe' })
    $script:scenario | Add-Member -NotePropertyName DockerReport -NotePropertyValue ([pscustomobject]@{
        Backend = 'WSL2'
        ReadinessState = 'ReadyForDockerInstall'
        Blockers = @()
        PendingPreparation = @()
        Warnings = @()
        OptionalFeatures = @{ 'Microsoft-Windows-Subsystem-Linux' = 'Enabled'; 'VirtualMachinePlatform' = 'Enabled' }
        WingetPath = 'C:\mock\winget.exe'
        Docker = [pscustomobject]@{ IsInstalled = $false; DockerCliPath = $null; DockerDesktopPath = $null }
    })
    $actual = Invoke-DockerSetupAction -Session ([pscustomobject]@{})
    Assert-ResultCode -Case $case -Actual $actual -Expected 0
    Assert-NativeSequence -Case $case -Expected @('Establecer WSL 2 por defecto', 'Instalar Docker Desktop via Winget', 'Verificar postcondicion Docker CLI')
}
catch {
    [void]$failures.Add(("Prueba interrumpida: {0}" -f $_.Exception.Message))
    Write-Host ("[FAIL] {0}" -f $failures[$failures.Count - 1]) -ForegroundColor Red
}

Write-Host ''
Write-Host ("Comprobaciones: {0}; fallos: {1}." -f $checks, $failures.Count) -ForegroundColor Cyan
if ($failures.Count -gt 0) { exit 1 }
Write-Host 'Pruebas de comportamiento completadas con mocks; no se ejecutaron herramientas del sistema.' -ForegroundColor Green
exit 0
