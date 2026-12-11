#requires -Version 5.1

<#
.SYNOPSIS
    Valida contratos estaticos del toolkit sin ejecutar diagnosticos ni reparaciones.

.DESCRIPTION
    Comprueba parser, encoding, wrappers, invariantes de seguridad, enlaces locales
    y la higiene de logs. No importa los motores, no invoca sus dispatchers y no
    ejecuta comandos de soporte sobre el equipo.
#>

[CmdletBinding()]
param()

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

$projectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$failures = New-Object Collections.Generic.List[string]
$checks = 0

function Add-ValidationResult {
    param(
        [Parameter(Mandatory = $true)][bool]$Succeeded,
        [Parameter(Mandatory = $true)][string]$Message
    )
    $script:checks++
    if ($Succeeded) {
        Write-Host ("[OK] {0}" -f $Message) -ForegroundColor Green
    }
    else {
        Write-Host ("[FAIL] {0}" -f $Message) -ForegroundColor Red
        [void]$script:failures.Add($Message)
    }
}

function Get-RelativeProjectPath {
    param([Parameter(Mandatory = $true)][string]$Path)
    return [IO.Path]::GetFullPath($Path).Substring($projectRoot.Length).TrimStart('\')
}

function Get-PowerShellAst {
    param([Parameter(Mandatory = $true)][string]$Path)
    $tokens = $null
    $errors = $null
    $ast = [Management.Automation.Language.Parser]::ParseFile($Path, [ref]$tokens, [ref]$errors)
    Add-ValidationResult -Succeeded ($errors.Count -eq 0) -Message ("Parser PowerShell: {0}" -f (Get-RelativeProjectPath $Path))
    foreach ($error in $errors) {
        Write-Host ("       Linea {0}: {1}" -f $error.Extent.StartLineNumber, $error.Message) -ForegroundColor Red
    }
    return $ast
}

Push-Location $projectRoot
try {
    $powerShellFiles = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'PowerShell') -Filter '*.ps1' -File | Sort-Object Name)
    Add-ValidationResult -Succeeded ($powerShellFiles.Count -eq 3) -Message 'Existen los tres motores PowerShell esperados.'

    $asts = @{}
    foreach ($file in $powerShellFiles) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-ValidationResult -Succeeded $hasBom -Message ("UTF-8 BOM para Windows PowerShell 5.1: {0}" -f $file.Name)
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        Add-ValidationResult -Succeeded (-not [regex]::IsMatch($text, '(?<!\r)\n')) -Message ("CRLF consistente: {0}" -f $file.Name)
        $asts[$file.Name] = Get-PowerShellAst -Path $file.FullName
    }

    $testFiles = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Tests') -Filter '*.ps1' -File | Sort-Object Name)
    Add-ValidationResult -Succeeded ($testFiles.Count -eq 2) -Message 'Existen los dos validadores PowerShell esperados.'
    foreach ($file in $testFiles) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
        Add-ValidationResult -Succeeded $hasBom -Message ("UTF-8 BOM de prueba: {0}" -f $file.Name)
        $text = [Text.Encoding]::UTF8.GetString($bytes)
        Add-ValidationResult -Succeeded (-not [regex]::IsMatch($text, '(?<!\r)\n')) -Message ("CRLF de prueba: {0}" -f $file.Name)
        [void](Get-PowerShellAst -Path $file.FullName)
    }

    $expectedWrappers = [ordered]@{
        '01-system-info.bat'            = 'SystemInfo'
        '02-health-report.bat'          = 'HealthReport'
        '03-disk-check-readonly.bat'    = 'DiskCheckReadOnly'
        '04-sfc-verify.bat'             = 'SfcVerify'
        '05-dism-scan.bat'              = 'DismScan'
        '06-sfc-repair.bat'             = 'SfcRepair'
        '07-dism-restorehealth.bat'     = 'DismRestoreHealth'
        '09-windows-update-repair.bat'  = 'WindowsUpdateRepair'
        '10-defender-scan.bat'          = 'DefenderScan'
        '11-temp-clean-safe.bat'        = 'TempCleanSafe'
        '12-startup-diagnostics.bat'    = 'StartupDiagnostics'
        '13-eventlog-export.bat'        = 'EventLogExport'
        '14-disk-repair-scheduled.bat'  = 'DiskRepairScheduled'
        '15-ram-test-launcher.bat'      = 'RamTest'
        '16-docker-prereq-check.bat'    = 'DockerCheck'
        '17-docker-setup.bat'           = 'DockerSetup'
        '99-full-safe-repair.bat'       = 'FullSafeRepair'
    }

    foreach ($entry in $expectedWrappers.GetEnumerator()) {
        $path = Join-Path (Join-Path $projectRoot 'Scripts') $entry.Key
        $exists = Test-Path -LiteralPath $path -PathType Leaf
        Add-ValidationResult -Succeeded $exists -Message ("Wrapper presente: {0}" -f $entry.Key)
        if (-not $exists) { continue }
        $content = Get-Content -LiteralPath $path -Raw
        $actionPattern = '(?m)^set "TECNICOPC_ACTION={0}"\r?$' -f [regex]::Escape($entry.Value)
        Add-ValidationResult -Succeeded ([regex]::IsMatch($content, $actionPattern)) -Message ("{0} mapea a {1}" -f $entry.Key, $entry.Value)
        Add-ValidationResult -Succeeded ([regex]::IsMatch($content, '(?m)^@"%~dp0_run-toolkit\.bat" %\*\r?$')) -Message ("{0} hace tail-call al helper" -f $entry.Key)
        Add-ValidationResult -Succeeded (-not [regex]::IsMatch($content, '(?im)^\s*call\b')) -Message ("{0} no pierde el exit code mediante CALL" -f $entry.Key)
    }

    $ownedBat = @(Get-ChildItem -LiteralPath $projectRoot -Filter '*.bat' -File) +
        @(Get-ChildItem -LiteralPath (Join-Path $projectRoot 'Scripts') -Filter '*.bat' -File)
    Add-ValidationResult -Succeeded ($ownedBat.Count -eq 22) -Message 'Inventario de 22 BAT controlado.'
    foreach ($file in $ownedBat) {
        $bytes = [IO.File]::ReadAllBytes($file.FullName)
        $isAscii = (@($bytes | Where-Object { $_ -gt 127 }).Count -eq 0)
        $text = [Text.Encoding]::ASCII.GetString($bytes)
        Add-ValidationResult -Succeeded $isAscii -Message ("BAT ASCII: {0}" -f (Get-RelativeProjectPath $file.FullName))
        Add-ValidationResult -Succeeded (-not [regex]::IsMatch($text, '(?<!\r)\n')) -Message ("BAT CRLF: {0}" -f (Get-RelativeProjectPath $file.FullName))
        Add-ValidationResult -Succeeded ($text -match 'DisableDelayedExpansion') -Message ("Delayed expansion deshabilitada: {0}" -f (Get-RelativeProjectPath $file.FullName))
    }

    $corePath = Join-Path $projectRoot 'PowerShell\Invoke-SupportToolkit.ps1'
    $commonPath = Join-Path $projectRoot 'PowerShell\SupportToolkit.Common.ps1'
    $networkPath = Join-Path $projectRoot 'PowerShell\Repair-NetworkStack.ps1'
    $core = Get-Content -LiteralPath $corePath -Raw
    $common = Get-Content -LiteralPath $commonPath -Raw
    $network = Get-Content -LiteralPath $networkPath -Raw

    $validActionsMatch = [regex]::Match($core, '(?s)\$validActions\s*=\s*@\((?<body>.*?)\)')
    $declaredActions = @([regex]::Matches($validActionsMatch.Groups['body'].Value, "'(?<name>[^']+)'") | ForEach-Object { $_.Groups['name'].Value })
    $expectedActions = @($expectedWrappers.Values)
    $sameActions = ($declaredActions.Count -eq $expectedActions.Count -and
        @($declaredActions | Where-Object { $expectedActions -notcontains $_ }).Count -eq 0 -and
        @($expectedActions | Where-Object { $declaredActions -notcontains $_ }).Count -eq 0)
    Add-ValidationResult -Succeeded $sameActions -Message 'Dispatcher y 17 wrappers core tienen cobertura exacta.'

    $forbiddenCommands = @(
        'wmic', 'wmic.exe', 'Set-DnsClientServerAddress', 'Set-NetFirewallProfile',
        'New-NetFirewallRule', 'Remove-NetFirewallRule', 'Set-NetAdapterAdvancedProperty',
        'Disable-NetAdapterBinding', 'Enable-NetAdapterBinding'
    )
    $commandAsts = @($asts.Values | ForEach-Object {
        $_.FindAll({ param($node) $node -is [Management.Automation.Language.CommandAst] }, $true)
    })
    $actualForbidden = @($commandAsts | Where-Object {
        $name = $_.GetCommandName()
        $name -and $forbiddenCommands -contains $name
    })
    Add-ValidationResult -Succeeded ($actualForbidden.Count -eq 0) -Message 'AST sin WMIC ni mutaciones DNS/firewall/offloads/bindings prohibidas.'

    $functionNames = @($asts.Values | ForEach-Object {
        $_.FindAll({ param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }, $true)
    } | ForEach-Object { $_.Name } | Sort-Object -Unique)
    $allowedExternalMutators = @(
        'Clear-DnsClientCache', 'Disable-NetAdapter', 'Enable-NetAdapter',
        'Invoke-CimMethod', 'Move-Item', 'New-Item', 'Remove-Item',
        'Remove-NetNeighbor', 'Rename-Item', 'Resume-Service', 'Set-Content',
        'Set-ItemProperty', 'Start-MpScan', 'Start-Service', 'Stop-Service'
    )
    $unreviewedMutators = @($commandAsts | ForEach-Object { $_.GetCommandName() } |
        Where-Object {
            $_ -and $functionNames -notcontains $_ -and
            $_ -notin @('New-Object','Set-StrictMode','Start-Sleep') -and
            ($_ -eq 'Invoke-CimMethod' -or $_ -match '^(?:Clear|Disable|Enable|Move|New|Register|Remove|Rename|Reset|Resume|Set|Start|Stop|Unregister)-') -and
            $allowedExternalMutators -notcontains $_
        } | Sort-Object -Unique)
    Add-ValidationResult -Succeeded ($unreviewedMutators.Count -eq 0) -Message 'Toda nueva primitiva mutadora externa requiere entrar en una allowlist revisada.'
    foreach ($name in $unreviewedMutators) { Write-Host ("       Mutador no revisado: {0}" -f $name) -ForegroundColor Red }

    $recursiveRemove = @($commandAsts | Where-Object {
        $_.GetCommandName() -eq 'Remove-Item' -and
        @($_.CommandElements | Where-Object {
            $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Recurse'
        }).Count -gt 0
    })
    Add-ValidationResult -Succeeded ($recursiveRemove.Count -eq 0) -Message 'AST sin Remove-Item -Recurse.'

    $forcedStop = @($commandAsts | Where-Object {
        $_.GetCommandName() -eq 'Stop-Service' -and
        @($_.CommandElements | Where-Object {
            $_ -is [Management.Automation.Language.CommandParameterAst] -and $_.ParameterName -eq 'Force'
        }).Count -gt 0
    })
    Add-ValidationResult -Succeeded ($forcedStop.Count -eq 0) -Message 'AST sin Stop-Service -Force.'

    Add-ValidationResult -Succeeded (($core + $common + $network) -notmatch '\$env:(SystemRoot|SystemDrive)') -Message 'Motores sin rutas privilegiadas tomadas del entorno heredado.'
    Add-ValidationResult -Succeeded ($core -notmatch '\$env:TEMP') -Message 'TempCleanSafe no confia en TEMP heredado.'
    Add-ValidationResult -Succeeded ($core -match 'Global\\TecnicoPc\.WindowsUpdateRepair\.v1') -Message 'Windows Update usa mutex global.'
    Add-ValidationResult -Succeeded ($core -match '\$chkdskCode -ne \$exitCodes\.Success') -Message 'FullSafe bloquea escrituras si CHKDSK no es Clean.'
    $fullSafeEvidenceDirected = (
        $core -match '\$sfcNeedsRepair\s*=\s*\(\$sfcOutcome\.State -eq ''Repairable''\)' -and
        $core -match '\$dismNeedsRepair\s*=\s*\(\$dismScanOutcome\.State -eq ''Repairable''\)' -and
        $core -match 'CheckHealth y ScanHealth dieron estados incompatibles' -and
        $core -match 'SFC VerifyOnly post-DISM'
    )
    Add-ValidationResult -Succeeded $fullSafeEvidenceDirected -Message 'FullSafe decide DISM/SFC por evidencia individual y verifica el efecto cruzado.'
    Add-ValidationResult -Succeeded ($core -match 'if \(\$scanOutcome\.State -ne ''Repairable''\)') -Message 'DISM directo no repara sin ScanHealth Repairable.'
    Add-ValidationResult -Succeeded ($common -match 'NativeErrorCode -eq 1223') -Message 'Cancelacion UAC se distingue de elevacion imposible.'
    Add-ValidationResult -Succeeded ($network -match 'CanProceed\s*= \(\$remoteEvidence\.Count -eq 0\)') -Message 'Sesion remota conocida bloquea acciones disruptivas.'
    Add-ValidationResult -Succeeded ($network -match '\$adapterRestartOutcome\.Failed -gt 0 -or \$adapterRestartOutcome\.RecoveryUnsafe -gt 0') -Message 'Falla de recuperacion de adaptador gobierna la salida.'
    Add-ValidationResult -Succeeded ($network -match 'HasOnLinkDefaultRoute') -Message 'Rutas default on-link se conservan.'
    Add-ValidationResult -Succeeded ($network -match 'ExternalServiceError') -Message 'HTTP 5xx se separa de una falla de transporte.'

    $networkBat = Get-Content -LiteralPath (Join-Path $projectRoot 'Scripts\08-network-repair.bat') -Raw
    Add-ValidationResult -Succeeded ($networkBat -match 'for %%C in \(0 10 20 21 22 23 30\)') -Message 'BAT de red normaliza contra la allowlist de exit codes.'

    $docs = @(
        (Join-Path $projectRoot 'README.md'),
        (Join-Path $projectRoot 'Scripts\Guia.md'),
        (Join-Path $projectRoot 'docs\SAFETY.md'),
        (Join-Path $projectRoot 'docs\ARCHITECTURE.md'),
        (Join-Path $projectRoot 'docs\NETWORK-TROUBLESHOOTING.md')
    )
    $brokenLinks = New-Object Collections.Generic.List[string]
    foreach ($document in $docs) {
        $content = Get-Content -LiteralPath $document -Raw
        foreach ($match in [regex]::Matches($content, '\[[^\]]+\]\((?<target>[^)]+)\)')) {
            $target = $match.Groups['target'].Value.Trim()
            if ($target -match '^(?:https?://|mailto:|#)') { continue }
            $pathPart = ($target -split '#', 2)[0]
            if ([string]::IsNullOrWhiteSpace($pathPart)) { continue }
            $resolved = [IO.Path]::GetFullPath((Join-Path (Split-Path -Parent $document) $pathPart))
            if (-not (Test-Path -LiteralPath $resolved)) {
                [void]$brokenLinks.Add(("{0} -> {1}" -f (Get-RelativeProjectPath $document), $target))
            }
        }
    }
    Add-ValidationResult -Succeeded ($brokenLinks.Count -eq 0) -Message 'Enlaces Markdown locales resuelven.'
    foreach ($link in $brokenLinks) { Write-Host ("       {0}" -f $link) -ForegroundColor Red }

    $git = Get-Command git.exe -ErrorAction SilentlyContinue
    if ($git) {
        $trackedLogs = @(& $git.Source -C $projectRoot ls-files -- logs)
        Add-ValidationResult -Succeeded ($LASTEXITCODE -eq 0 -and $trackedLogs.Count -eq 1 -and $trackedLogs[0] -eq 'logs/.gitkeep') -Message 'Git versiona solamente logs/.gitkeep.'
    }
    else {
        Write-Host '[INFO] Git no esta disponible; se omite la comprobacion del indice de logs.' -ForegroundColor Yellow
    }
}
catch {
    [void]$failures.Add(("Validacion interrumpida: {0}" -f $_.Exception.Message))
    Write-Host ("[FAIL] {0}" -f $failures[$failures.Count - 1]) -ForegroundColor Red
}
finally {
    Pop-Location
}

Write-Host ''
Write-Host ("Comprobaciones: {0}; fallos: {1}." -f $checks, $failures.Count) -ForegroundColor Cyan
if ($failures.Count -gt 0) {
    exit 1
}
Write-Host 'Validacion estatica completada. No se ejecutaron acciones del toolkit.' -ForegroundColor Green
exit 0
