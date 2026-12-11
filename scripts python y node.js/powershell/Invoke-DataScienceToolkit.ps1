#requires -Version 5.1

<#
.SYNOPSIS
    Automatiza el diagnostico, actualizacion e instalacion de entornos de Ciencia de Datos en Python y Node.js.

.DESCRIPTION
    Modulo de automatizacion para pipelines de ingenieria de datos y soporte tecnico de TecnicoPc.
    Permite orquestar diagnosticos de hardware, resolucion segura de paquetes Python con uv/pip,
    actualizacion de Node.js y ejecucion de benchmarks de rendimiento.

.PARAMETER Action
    Accion a ejecutar: Diagnose, UpdatePython, InstallDataScience, UpdateNode, Benchmark, DockerCheck, DockerSetup, All.

.PARAMETER Profile
    Perfil de ciencia de datos a instalar (1 a 8, o core-ds, data-engineering, ml-statistical, full-stack, etc.).

.PARAMETER VenvPath
    Ruta opcional para crear o usar un entorno virtual aislado (.venv).

.PARAMETER DryRun
    Simula las operaciones sin aplicar cambios en el sistema.

.PARAMETER ExportJson
    Ruta del archivo para exportar la telemetria y reportes estructurados en formato JSON.

.EXAMPLE
    .\Invoke-DataScienceToolkit.ps1 -Action Diagnose
    .\Invoke-DataScienceToolkit.ps1 -Action UpdatePython -DryRun
    .\Invoke-DataScienceToolkit.ps1 -Action InstallDataScience -Profile full-stack -VenvPath ".\.venv"
#>

[CmdletBinding()]
param(
    [Parameter(Mandatory = $false, Position = 0)]
    [ValidateSet('Diagnose', 'UpdatePython', 'InstallDataScience', 'UpdateNode', 'Benchmark', 'DockerCheck', 'DockerSetup', 'All')]
    [string]$Action = 'Diagnose',

    [Parameter(Mandatory = $false)]
    [string]$Profile = 'full-stack',

    [Parameter(Mandatory = $false)]
    [string]$VenvPath = $null,

    [Parameter(Mandatory = $false)]
    [switch]$DryRun,

    [Parameter(Mandatory = $false)]
    [string]$ExportJson = $null,

    [Parameter(Mandatory = $false)]
    [switch]$NonInteractive,

    [Parameter(Mandatory = $false)]
    [switch]$AllowGlobal,

    [Parameter(Mandatory = $false)]
    [switch]$PrepareOnly,

    [Parameter(Mandatory = $false)]
    [ValidateSet('WSL2', 'HyperV')]
    [string]$DockerBackend = 'WSL2'
)

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $PSScriptRoot
$pythonDir = Join-Path $scriptDir 'python'
$nodeDir = Join-Path $scriptDir 'node'

Write-Host ('=' * 70) -ForegroundColor Cyan
Write-Host (' TECNICOPC - DATA SCIENCE & DATA ENGINEERING AUTOMATION TOOLKIT') -ForegroundColor Cyan
Write-Host ('=' * 70) -ForegroundColor Cyan
Write-Host ("[*] Accion solicitada: {0}" -f $Action) -ForegroundColor Yellow

function Invoke-PythonScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [Parameter(Mandatory = $false)][string[]]$Arguments = @()
    )
    $scriptPath = Join-Path $pythonDir $ScriptName
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        throw ("No se encontro el script Python: {0}" -f $scriptPath)
    }

    $pythonExe = (Get-Command 'python.exe' -ErrorAction SilentlyContinue)
    if (-not $pythonExe) {
        throw 'Python.exe no se encuentra en el PATH del sistema.'
    }

    $allArgs = @($scriptPath) + $Arguments
    & $pythonExe.Source $allArgs
    $code = $LASTEXITCODE
    return $code
}

function Invoke-NodeScript {
    param(
        [Parameter(Mandatory = $true)][string]$ScriptName,
        [Parameter(Mandatory = $false)][string[]]$Arguments = @()
    )
    $scriptPath = Join-Path $nodeDir $ScriptName
    if (-not (Test-Path -LiteralPath $scriptPath)) {
        throw ("No se encontro el script Node.js: {0}" -f $scriptPath)
    }

    $nodeExe = (Get-Command 'node.exe' -ErrorAction SilentlyContinue)
    if (-not $nodeExe) {
        throw 'Node.exe no se encuentra en el PATH del sistema.'
    }

    $allArgs = @($scriptPath) + $Arguments
    & $nodeExe.Source $allArgs
    $code = $LASTEXITCODE
    return $code
}

$exitCode = 0

try {
    switch ($Action) {
        'Diagnose' {
            Write-Host "`n--- DIAGNOSTICO DE HARDWARE Y PYTHON ---" -ForegroundColor Green
            $pyArgs = @()
            if ($ExportJson) { $pyArgs += @('--export-json', $ExportJson) }
            $res = Invoke-PythonScript -ScriptName 'hardware_diag.py' -Arguments $pyArgs
            $exitCode = [int]$res

            Write-Host "`n--- DIAGNOSTICO DE MOTOR V8 Y NODE.JS ---" -ForegroundColor Green
            $nodeRes = Invoke-NodeScript -ScriptName 'diagnose_node_env.js'
            if ([int]$nodeRes -ne 0) { $exitCode = [int]$nodeRes }
        }

        'UpdatePython' {
            Write-Host "`n--- ACTUALIZACION SEGURA DE PAQUETES PYTHON ---" -ForegroundColor Green
            $pyArgs = @()
            if ($AllowGlobal) { $pyArgs += '--allow-global' }
            if ($DryRun) { $pyArgs += '--dry-run' }
            if ($NonInteractive) { $pyArgs += '--non-interactive' }
            if ($ExportJson) { $pyArgs += @('--export-json', $ExportJson) }
            $res = Invoke-PythonScript -ScriptName 'env_manager.py' -Arguments $pyArgs
            $exitCode = [int]$res
        }

        'InstallDataScience' {
            Write-Host "`n--- INSTALACION DE ENTORNO DE CIENCIA DE DATOS ---" -ForegroundColor Green
            $pyArgs = @('--profile', $Profile)
            if ($VenvPath) { $pyArgs += @('--venv', $VenvPath) } else { $pyArgs += '--global' }
            if ($DryRun) { $pyArgs += '--dry-run' }
            if ($NonInteractive) { $pyArgs += '--non-interactive' }
            if ($ExportJson) { $pyArgs += @('--export-json', $ExportJson) }
            $res = Invoke-PythonScript -ScriptName 'ds_installer.py' -Arguments $pyArgs
            $exitCode = [int]$res
        }

        'UpdateNode' {
            Write-Host "`n--- ACTUALIZACION Y AUDITORIA DE NODE.JS ---" -ForegroundColor Green
            $nodeArgs = @()
            if ($DryRun) { $nodeArgs += '--check' }
            $nodeRes = Invoke-NodeScript -ScriptName 'manage_node_env.js' -Arguments $nodeArgs
            $exitCode = [int]$nodeRes
        }

        'Benchmark' {
            Write-Host "`n--- SUITE DE BENCHMARK DE RENDIMIENTO ANALITICO ---" -ForegroundColor Green
            $pyArgs = @('--quick')
            if ($ExportJson) { $pyArgs += @('--export-json', $ExportJson) }
            $res = Invoke-PythonScript -ScriptName 'benchmark_engine.py' -Arguments $pyArgs
            $exitCode = [int]$res

            Write-Host "`n--- BENCHMARK DE PROCESAMIENTO DE DATOS EN NODE.JS ---" -ForegroundColor Green
            $nodeArgs = @('--quick')
            if ($ExportJson) { $nodeArgs += @('--export-json', $ExportJson) }
            $nodeRes = Invoke-NodeScript -ScriptName 'benchmark_node_data.js' -Arguments $nodeArgs
            if ([int]$nodeRes -ne 0 -and $exitCode -eq 0) { $exitCode = [int]$nodeRes }
        }

        { $_ -in @('DockerCheck', 'DockerSetup') } {
            $supportScript = Join-Path (Split-Path -Parent $scriptDir) 'PowerShell\Invoke-SupportToolkit.ps1'
            if (-not (Test-Path -LiteralPath $supportScript -PathType Leaf)) {
                throw ("No se encontro el motor principal del toolkit: {0}" -f $supportScript)
            }
            $dkArgs = @('-Action', $Action, '-DockerBackend', $DockerBackend)
            if ($Action -eq 'DockerSetup' -and ($PrepareOnly -or $DryRun)) { $dkArgs += '-PrepareOnly' }
            if ($NonInteractive) { $dkArgs += '-NonInteractive' }
            & $supportScript @dkArgs
            $exitCode = [int]$LASTEXITCODE
        }

        'All' {
            Write-Host "`n=== EJECUTANDO FLUJO COMPLETO DE AUTOMATIZACION ===" -ForegroundColor Magenta
            $codes = @(
                [int](Invoke-PythonScript -ScriptName 'hardware_diag.py'),
                [int](Invoke-PythonScript -ScriptName 'env_manager.py' -Arguments @('--check')),
                [int](Invoke-NodeScript -ScriptName 'manage_node_env.js' -Arguments @('--check')),
                [int](Invoke-PythonScript -ScriptName 'benchmark_engine.py' -Arguments @('--quick'))
            )
            $nonZero = @($codes | Where-Object { $_ -ne 0 })
            $exitCode = if ($nonZero.Count -gt 0) { $nonZero[0] } else { 0 }
        }
    }
}
catch {
    Write-Host ("[-] Error durante la ejecucion: {0}" -f $_.Exception.Message) -ForegroundColor Red
    $exitCode = 1
}

Write-Host "`n"
Write-Host ("[*] Proceso finalizado con codigo de salida: {0}" -f $exitCode) -ForegroundColor Cyan
exit $exitCode
