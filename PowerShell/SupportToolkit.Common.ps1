#requires -Version 5.1

Set-StrictMode -Version 2.0

$script:SupportToolkitExitCodes = @{
    Success           = 0
    Failure           = 1
    InvalidRequest    = 2
    Cancelled         = 3
    PartialSuccess    = 4
    ElevationRequired = 5
    RebootRequired    = 3010
}

function Get-SupportToolkitExitCodes {
    [CmdletBinding()]
    param()

    return $script:SupportToolkitExitCodes.Clone()
}

function Test-SupportToolkitAdministrator {
    [CmdletBinding()]
    param()

    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function ConvertTo-SupportToolkitCommandLineArgument {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Value)

    if ($null -eq $Value -or $Value.Length -eq 0) {
        return '""'
    }

    if ($Value -notmatch '[\s"]') {
        return $Value
    }

    $builder = New-Object Text.StringBuilder
    [void]$builder.Append('"')
    $backslashes = 0

    foreach ($character in $Value.ToCharArray()) {
        if ($character -eq '\') {
            $backslashes++
            continue
        }

        if ($character -eq '"') {
            [void]$builder.Append(('\' * (($backslashes * 2) + 1)))
            [void]$builder.Append('"')
        }
        else {
            if ($backslashes -gt 0) {
                [void]$builder.Append(('\' * $backslashes))
            }
            [void]$builder.Append($character)
        }
        $backslashes = 0
    }

    if ($backslashes -gt 0) {
        [void]$builder.Append(('\' * ($backslashes * 2)))
    }
    [void]$builder.Append('"')
    return $builder.ToString()
}

function Join-SupportToolkitArguments {
    [CmdletBinding()]
    param([string[]]$ArgumentList = @())

    return (($ArgumentList | ForEach-Object {
                ConvertTo-SupportToolkitCommandLineArgument -Value ([string]$_)
            }) -join ' ')
}

function Get-SupportToolkitWindowsDirectory {
    [CmdletBinding()]
    param()

    $path = [Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Container)) {
        throw 'Windows no devolvio un directorio de instalacion canonico y accesible.'
    }
    return [IO.Path]::GetFullPath($path).TrimEnd('\')
}

function Get-SupportToolkitSystemDirectory {
    [CmdletBinding()]
    param()

    $path = [Environment]::SystemDirectory
    if ([string]::IsNullOrWhiteSpace($path) -or -not (Test-Path -LiteralPath $path -PathType Container)) {
        throw 'Windows no devolvio un directorio System32 canonico y accesible.'
    }
    return [IO.Path]::GetFullPath($path).TrimEnd('\')
}

function Get-SupportToolkitSystemVolume {
    [CmdletBinding()]
    param()

    $root = [IO.Path]::GetPathRoot((Get-SupportToolkitWindowsDirectory))
    if ([string]::IsNullOrWhiteSpace($root)) {
        throw 'No se pudo derivar el volumen de Windows desde su directorio canonico.'
    }
    $volume = $root.TrimEnd('\')
    if ($volume -notmatch '^[A-Za-z]:$') {
        throw ("Volumen de Windows no compatible con este toolkit: {0}" -f $volume)
    }
    return $volume
}

function Get-SupportToolkitSystemToolPath {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][ValidatePattern('^[A-Za-z0-9_.-]+\.exe$')][string]$Name)

    $path = Join-Path (Get-SupportToolkitSystemDirectory) $Name
    if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
        throw ("No se encontro la herramienta de Windows: {0}" -f $path)
    }
    return $path
}

function Get-SupportToolkitPowerShellPath {
    [CmdletBinding()]
    param()

    $windowsPowerShell = Join-Path (Get-SupportToolkitSystemDirectory) 'WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $windowsPowerShell -PathType Leaf) {
        return $windowsPowerShell
    }

    return $null
}

function Invoke-SupportToolkitElevation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$ScriptPath,
        [Parameter(Mandatory = $true)][string]$Action,
        [switch]$Force,
        [switch]$NonInteractive,
        [string]$LogRoot,
        [switch]$PrepareOnly,
        [string]$DockerBackend
    )

    $powerShellPath = Get-SupportToolkitPowerShellPath
    if (-not $powerShellPath) {
        Write-Host '[ERROR] No se encontro Windows PowerShell.' -ForegroundColor Red
        return $script:SupportToolkitExitCodes.ElevationRequired
    }

    $arguments = @('-NoLogo', '-NoProfile')
    # Bypass aplica solamente al proceso hijo y exclusivamente al script local del toolkit.
    $arguments += @('-ExecutionPolicy', 'Bypass', '-File', $ScriptPath, '-Action', $Action, '-Elevated')
    if ($Force) { $arguments += '-Force' }
    if ($NonInteractive) { $arguments += '-NonInteractive' }
    if ($LogRoot) { $arguments += @('-LogRoot', $LogRoot) }
    if ($PrepareOnly) { $arguments += '-PrepareOnly' }
    if ($DockerBackend) { $arguments += @('-DockerBackend', $DockerBackend) }

    try {
        $startInfo = New-Object Diagnostics.ProcessStartInfo
        $startInfo.FileName = $powerShellPath
        $startInfo.Arguments = Join-SupportToolkitArguments -ArgumentList $arguments
        $startInfo.UseShellExecute = $true
        $startInfo.Verb = 'runas'
        $process = [Diagnostics.Process]::Start($startInfo)
        if (-not $process) {
            throw 'Windows no inicio el proceso elevado.'
        }
        $process.WaitForExit()
        return [int]$process.ExitCode
    }
    catch [ComponentModel.Win32Exception] {
        if ($_.Exception.NativeErrorCode -eq 1223) {
            Write-Host '[INFO] Elevacion cancelada por el operador.' -ForegroundColor Yellow
            return $script:SupportToolkitExitCodes.Cancelled
        }
        Write-Host ("[ERROR] No se pudo obtener elevacion: {0}" -f $_.Exception.Message) -ForegroundColor Red
        return $script:SupportToolkitExitCodes.ElevationRequired
    }
    catch {
        Write-Host ("[ERROR] No se pudo obtener elevacion: {0}" -f $_.Exception.Message) -ForegroundColor Red
        return $script:SupportToolkitExitCodes.ElevationRequired
    }
}

function Get-SupportToolkitDefaultLogRoot {
    [CmdletBinding()]
    param()

    return [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\logs\sessions'))
}

function New-SupportToolkitSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)][string]$Action,
        [string]$LogRoot
    )

    if ([string]::IsNullOrWhiteSpace($LogRoot)) {
        $LogRoot = Get-SupportToolkitDefaultLogRoot
    }
    $LogRoot = [IO.Path]::GetFullPath($LogRoot)
    [void](New-Item -ItemType Directory -Path $LogRoot -Force -ErrorAction Stop)

    $stamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
    $shortId = [Guid]::NewGuid().ToString('N').Substring(0, 8)
    $safeAction = $Action -replace '[^A-Za-z0-9_-]', '_'
    $sessionId = '{0}_{1}_{2}' -f $stamp, $safeAction, $shortId
    $directory = Join-Path $LogRoot $sessionId
    [void](New-Item -ItemType Directory -Path $directory -ErrorAction Stop)

    $session = [pscustomobject]@{
        SchemaVersion = 1
        SessionId     = $sessionId
        Action        = $Action
        Status        = 'Running'
        ExitCode      = $null
        StartedAt     = (Get-Date)
        EndedAt       = $null
        ComputerName  = [Environment]::MachineName
        UserName      = [Environment]::UserName
        IsElevated    = (Test-SupportToolkitAdministrator)
        PowerShell    = $PSVersionTable.PSVersion.ToString()
        LogDirectory  = $directory
        SessionLog    = (Join-Path $directory 'session.log')
        ManifestPath  = (Join-Path $directory 'manifest.json')
        SummaryPath   = (Join-Path $directory 'summary.txt')
        Steps         = (New-Object Collections.ArrayList)
        Recommendations = (New-Object Collections.ArrayList)
    }

    Write-SupportToolkitMessage -Session $session -Level INFO -Message ("Sesion iniciada: {0}" -f $sessionId)
    Save-SupportToolkitManifest -Session $session
    return $session
}

function Write-SupportToolkitMessage {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [ValidateSet('INFO', 'OK', 'WARN', 'ERROR')][string]$Level = 'INFO',
        [Parameter(Mandatory = $true)][string]$Message
    )

    $line = '{0} [{1}] {2}' -f (Get-Date -Format 'yyyy-MM-dd HH:mm:ss.fff'), $Level, $Message
    try {
        Add-Content -LiteralPath $Session.SessionLog -Value $line -Encoding UTF8 -ErrorAction Stop
    }
    catch {
        Write-Verbose ("No se pudo escribir session.log: {0}" -f $_.Exception.Message)
    }

    $color = switch ($Level) {
        'OK' { 'Green' }
        'WARN' { 'Yellow' }
        'ERROR' { 'Red' }
        default { 'Cyan' }
    }
    Write-Host ("[{0}] {1}" -f $Level, $Message) -ForegroundColor $color
}

function Get-SupportToolkitSafeName {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)][string]$Name)

    $safe = $Name -replace '[^A-Za-z0-9._-]', '-'
    $safe = $safe.Trim('-')
    if ([string]::IsNullOrWhiteSpace($safe)) { return 'artifact' }
    return $safe
}

function New-SupportToolkitArtifactPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$Extension
    )

    $safeName = Get-SupportToolkitSafeName -Name $Name
    $safeExtension = $Extension.TrimStart('.') -replace '[^A-Za-z0-9]', ''
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmssfff'
    $candidate = Join-Path $Session.LogDirectory ("{0}-{1}.{2}" -f $stamp, $safeName, $safeExtension)
    $counter = 1
    while (Test-Path -LiteralPath $candidate) {
        $candidate = Join-Path $Session.LogDirectory ("{0}-{1}-{2}.{3}" -f $stamp, $safeName, $counter, $safeExtension)
        $counter++
    }
    return $candidate
}

function Add-SupportToolkitStepResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][ValidateSet('Success', 'Warning', 'Failed', 'Skipped', 'Cancelled')][string]$Status,
        [int]$ExitCode = 0,
        [string]$Message,
        [string]$Command,
        [string]$StdOutPath,
        [string]$StdErrPath,
        [double]$DurationSeconds = 0,
        [hashtable]$Details
    )

    $step = [pscustomobject]@{
        Index           = $Session.Steps.Count + 1
        Name            = $Name
        Status          = $Status
        ExitCode        = $ExitCode
        Message         = $Message
        Command         = $Command
        StdOutPath      = $StdOutPath
        StdErrPath      = $StdErrPath
        DurationSeconds = [Math]::Round($DurationSeconds, 3)
        Timestamp       = (Get-Date)
        Details         = $Details
    }
    [void]$Session.Steps.Add($step)
    Save-SupportToolkitManifest -Session $Session
    return $step
}

function Add-SupportToolkitRecommendation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Message
    )

    if (-not $Session.Recommendations.Contains($Message)) {
        [void]$Session.Recommendations.Add($Message)
    }
}

function Save-SupportToolkitManifest {
    [CmdletBinding()]
    param([Parameter(Mandatory = $true)]$Session)

    $temporaryPath = $Session.ManifestPath + '.tmp'
    try {
        $json = ConvertTo-Json -InputObject $Session -Depth 8
        [IO.File]::WriteAllText($temporaryPath, $json, (New-Object Text.UTF8Encoding($false)))
        Move-Item -LiteralPath $temporaryPath -Destination $Session.ManifestPath -Force
    }
    catch {
        if (Test-Path -LiteralPath $temporaryPath) {
            Remove-Item -LiteralPath $temporaryPath -Force -ErrorAction SilentlyContinue
        }
        throw ("No se pudo actualizar manifest.json: {0}" -f $_.Exception.Message)
    }
}

function Confirm-SupportToolkitAction {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Prompt,
        [string]$Risk,
        [switch]$Force,
        [switch]$NonInteractive
    )

    if ($Force) {
        Write-SupportToolkitMessage -Session $Session -Level WARN -Message 'Confirmacion omitida por -Force.'
        return $true
    }
    if ($NonInteractive) {
        Write-SupportToolkitMessage -Session $Session -Level ERROR -Message 'La accion requiere confirmacion; use -Force solamente si acepta el riesgo.'
        return $false
    }

    if ($Risk) {
        Write-SupportToolkitMessage -Session $Session -Level WARN -Message $Risk
    }
    $answer = Read-Host ("{0} [s/N]" -f $Prompt)
    return ($answer -match '^(?i:s|si|sí)$')
}

function Invoke-SupportToolkitNativeProcess {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][string]$FilePath,
        [string[]]$ArgumentList = @(),
        [int[]]$SuccessExitCodes = @(0),
        [Text.Encoding]$StandardOutputEncoding = $null
    )

    $resolvedCommand = Get-Command $FilePath -ErrorAction SilentlyContinue
    if ($resolvedCommand) {
        $resolvedPath = $resolvedCommand.Source
        if (-not $resolvedPath) { $resolvedPath = $resolvedCommand.Definition }
    }
    elseif (Test-Path -LiteralPath $FilePath -PathType Leaf) {
        $resolvedPath = [IO.Path]::GetFullPath($FilePath)
    }
    else {
        $message = "No se encontro el ejecutable requerido: $FilePath"
        Write-SupportToolkitMessage -Session $Session -Level ERROR -Message $message
        return Add-SupportToolkitStepResult -Session $Session -Name $Name -Status Failed -ExitCode $script:SupportToolkitExitCodes.InvalidRequest -Message $message
    }

    $safeName = Get-SupportToolkitSafeName -Name $Name
    $prefix = '{0:D2}-{1}' -f ($Session.Steps.Count + 1), $safeName
    $stdoutPath = Join-Path $Session.LogDirectory ($prefix + '.stdout.txt')
    $stderrPath = Join-Path $Session.LogDirectory ($prefix + '.stderr.txt')
    $argumentLine = Join-SupportToolkitArguments -ArgumentList $ArgumentList
    $displayCommand = '"{0}" {1}' -f $resolvedPath, $argumentLine
    Write-SupportToolkitMessage -Session $Session -Level INFO -Message ("Ejecutando: {0}" -f $Name)

    $stopwatch = [Diagnostics.Stopwatch]::StartNew()
    $exitCode = $script:SupportToolkitExitCodes.Failure
    $stdout = ''
    $stderr = ''
    $process = $null

    try {
        $startInfo = New-Object Diagnostics.ProcessStartInfo
        $startInfo.FileName = $resolvedPath
        $startInfo.Arguments = $argumentLine
        $startInfo.UseShellExecute = $false
        $startInfo.CreateNoWindow = $true
        $startInfo.RedirectStandardOutput = $true
        $startInfo.RedirectStandardError = $true
        if ($null -ne $StandardOutputEncoding) {
            $startInfo.StandardOutputEncoding = $StandardOutputEncoding
            $startInfo.StandardErrorEncoding = $StandardOutputEncoding
        }
        $process = New-Object Diagnostics.Process
        $process.StartInfo = $startInfo
        if (-not $process.Start()) { throw 'El proceso no pudo iniciarse.' }

        $stdoutTask = $process.StandardOutput.ReadToEndAsync()
        $stderrTask = $process.StandardError.ReadToEndAsync()
        $process.WaitForExit()
        $stdout = $stdoutTask.Result
        $stderr = $stderrTask.Result
        $exitCode = [int]$process.ExitCode
    }
    catch {
        $stderr = $_ | Out-String
        $exitCode = $script:SupportToolkitExitCodes.Failure
    }
    finally {
        $stopwatch.Stop()
        if ($process) { $process.Dispose() }
        [IO.File]::WriteAllText($stdoutPath, [string]$stdout, (New-Object Text.UTF8Encoding($false)))
        [IO.File]::WriteAllText($stderrPath, [string]$stderr, (New-Object Text.UTF8Encoding($false)))
    }

    $succeeded = $SuccessExitCodes -contains $exitCode
    if ($succeeded) {
        Write-SupportToolkitMessage -Session $Session -Level OK -Message ("{0} finalizo con codigo {1}." -f $Name, $exitCode)
        $status = 'Success'
        $message = 'Comando completado.'
    }
    else {
        Write-SupportToolkitMessage -Session $Session -Level ERROR -Message ("{0} fallo con codigo {1}. Revise stdout/stderr." -f $Name, $exitCode)
        $status = 'Failed'
        $message = 'El comando devolvio un codigo no exitoso.'
    }

    return Add-SupportToolkitStepResult -Session $Session -Name $Name -Status $status -ExitCode $exitCode -Message $message -Command $displayCommand -StdOutPath $stdoutPath -StdErrPath $stderrPath -DurationSeconds $stopwatch.Elapsed.TotalSeconds -Details @{}
}

function Export-SupportToolkitJson {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][string]$Name,
        [Parameter(Mandatory = $true)][AllowNull()][AllowEmptyCollection()]$InputObject,
        [int]$Depth = 6
    )

    $path = New-SupportToolkitArtifactPath -Session $Session -Name $Name -Extension 'json'
    if ($null -eq $InputObject) {
        $json = 'null'
    }
    else {
        $json = ConvertTo-Json -InputObject $InputObject -Depth $Depth
    }
    [IO.File]::WriteAllText($path, $json, (New-Object Text.UTF8Encoding($false)))
    return $path
}

function Complete-SupportToolkitSession {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]$Session,
        [Parameter(Mandatory = $true)][int]$ExitCode
    )

    $status = switch ($ExitCode) {
        0 { 'Success' }
        3 { 'Cancelled' }
        4 { 'PartialSuccess' }
        3010 { 'RebootRequired' }
        default { 'Failed' }
    }
    $Session.ExitCode = $ExitCode
    $Session.Status = $status
    $Session.EndedAt = Get-Date

    $summary = New-Object Collections.Generic.List[string]
    $summary.Add('TECNICOPC - RESUMEN DE SOPORTE')
    $summary.Add(('Sesion: {0}' -f $Session.SessionId))
    $summary.Add(('Accion: {0}' -f $Session.Action))
    $summary.Add(('Estado: {0}' -f $Session.Status))
    $summary.Add(('Codigo de salida: {0}' -f $ExitCode))
    $summary.Add(('Inicio: {0:yyyy-MM-dd HH:mm:ss}' -f $Session.StartedAt))
    $summary.Add(('Fin: {0:yyyy-MM-dd HH:mm:ss}' -f $Session.EndedAt))
    $summary.Add('')
    $summary.Add('PASOS:')
    foreach ($step in $Session.Steps) {
        $outcomeSuffix = ''
        if ($step.Details -is [Collections.IDictionary] -and $step.Details.Contains('Outcome')) {
            $outcomeSuffix = '; outcome {0}' -f $step.Details['Outcome']
        }
        $summary.Add(('[{0}] {1} - {2} (codigo {3}{4})' -f $step.Status, $step.Name, $step.Message, $step.ExitCode, $outcomeSuffix))
    }
    if ($Session.Recommendations.Count -gt 0) {
        $summary.Add('')
        $summary.Add('RECOMENDACIONES:')
        foreach ($recommendation in $Session.Recommendations) {
            $summary.Add(('- {0}' -f $recommendation))
        }
    }
    $summary.Add('')
    $summary.Add(('Evidencia: {0}' -f $Session.LogDirectory))
    [IO.File]::WriteAllLines($Session.SummaryPath, $summary, (New-Object Text.UTF8Encoding($false)))
    Save-SupportToolkitManifest -Session $Session

    $level = if ($ExitCode -eq 0 -or $ExitCode -eq 3010) { 'OK' } elseif ($ExitCode -eq 4) { 'WARN' } else { 'ERROR' }
    Write-SupportToolkitMessage -Session $Session -Level $level -Message ("Sesion finalizada: {0}. Evidencia: {1}" -f $status, $Session.LogDirectory)
    return $ExitCode
}
