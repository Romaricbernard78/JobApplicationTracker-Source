[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

$sourceRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$tempRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("JAT-Services-" + [Guid]::NewGuid().ToString("N"))
$script:Passed = 0
$script:Failed = 0
$script:Failures = [System.Collections.Generic.List[string]]::new()
$script:GuiStartCalled = $false
$script:GuiWindowFactoryAvailable = $false
$script:ChromeWasRunningInGui = $false
$script:ReceivedChromeRequest = $null
$script:EngineRequestReceived = $null
$script:EngineSendAcknowledgement = $null
$script:RegisteredHttpCommand = $null
$script:RegisteredHttpCommandName = $null
$script:HttpRequestResult = $null
$script:HttpCommandWasUnregistered = $false
$engine = $null

function Assert-JatServiceTest {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:Passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:Failed++
        $script:Failures.Add($Name + " : " + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

try {
    $corePath = Join-Path $tempRoot "Core"
    $chromePath = Join-Path $tempRoot "Modules/Communication/Chrome"
    $httpPath = Join-Path $tempRoot "Modules/Communication/Http"
    $guiPath = Join-Path $tempRoot "Modules/Interface/GUI"
    New-Item -ItemType Directory -Path $corePath -Force | Out-Null
    New-Item -ItemType Directory -Path $chromePath -Force | Out-Null
    New-Item -ItemType Directory -Path $httpPath -Force | Out-Null
    New-Item -ItemType Directory -Path $guiPath -Force | Out-Null

    foreach ($fileName in @("Engine.psm1", "HierarchicalExecutor.psm1", "ModuleManager.psm1", "Contracts.psm1")) {
        Copy-Item -LiteralPath (Join-Path $sourceRoot ("Core/" + $fileName)) -Destination (Join-Path $corePath $fileName) -Force
    }
    Copy-Item -LiteralPath (Join-Path $sourceRoot "Modules/Communication/Chrome/Chrome.psm1") -Destination (Join-Path $chromePath "Chrome.psm1") -Force
    Copy-Item -LiteralPath (Join-Path $sourceRoot "Modules/Communication/Http/Http.psm1") -Destination (Join-Path $httpPath "Http.psm1") -Force
    Copy-Item -LiteralPath (Join-Path $sourceRoot "Modules/Interface/GUI/GUI.psm1") -Destination (Join-Path $guiPath "GUI.psm1") -Force

    $registry = @{
        SchemaVersion = 2
        Modules = @(
            @{
                Id = "Communication.Http"
                Type = "Communication"
                Role = "Service"
                Path = "Modules/Communication/Http/Http.psm1"
                Enabled = $true
                Priority = 5
                Dependencies = @()
            },
            @{
                Id = "Communication.Chrome"
                Type = "Communication"
                Role = "Service"
                Path = "Modules/Communication/Chrome/Chrome.psm1"
                Enabled = $true
                Priority = 10
                Dependencies = @()
            },
            @{
                Id = "Interface.GUI"
                Type = "Interface"
                Role = "Service"
                Path = "Modules/Interface/GUI/GUI.psm1"
                Enabled = $true
                Priority = 100
                Dependencies = @("Communication.Http", "Communication.Chrome")
            }
        )
    }
    $registry | ConvertTo-Json -Depth 20 | Set-Content -LiteralPath (Join-Path $corePath "module-registry.json") -Encoding UTF8

    $engine = Import-Module -Name (Join-Path $corePath "Engine.psm1") -Force -PassThru
    $startEngineCommand = $engine.ExportedCommands["Start-JatEngine"]

    $context = @{
        StartGui = {
            param($GuiContext)
            $script:GuiStartCalled = $true
            if ($null -eq $script:RegisteredHttpCommand) { throw "HTTP command was not registered before GUI startup." }
            $script:HttpRequestResult = & $script:RegisteredHttpCommand -Uri "https://api.jenesuispasuncv.fr/test" -Headers @{ Accept = "application/json" }
            $script:ChromeWasRunningInGui = [JatChromePipeTransport]::IsRunning
            $script:GuiWindowFactoryAvailable = ($GuiContext.CreateMainWindow -is [scriptblock])

            $sendCommand = $engine.ExportedCommands["Send-JatEngineChromeMessage"]
            $script:EngineSendAcknowledgement = & $sendCommand -Message @{ action = "capture"; path = "C:\JAT\capture.htm" } -ProjectRoot $tempRoot
            $script:ReceivedChromeRequest = & $GuiContext.ReceiveChromeRequest
            $script:EngineRequestReceived = & $GuiContext.SubmitEngineRequest -Request @{
                Action = "AnalyzeCapture"
                CapturePath = "C:\JAT\capture.htm"
            }

            return [PSCustomObject]@{
                Acknowledgement = $script:EngineSendAcknowledgement
            }
        }
        AllowedHosts = @("api.jenesuispasuncv.fr")
        HttpRequestExecutor = {
            param($Uri, $Method, $TimeoutSec, $Headers)
            return [PSCustomObject]@{ Uri = $Uri; Method = $Method }
        }
        OnHttpReady = {
            param($RequestCommand)
            $script:RegisteredHttpCommand = $RequestCommand
            $script:RegisteredHttpCommandName = $RequestCommand.Name
        }
        OnHttpStopped = {
            $script:RegisteredHttpCommand = $null
            $script:HttpCommandWasUnregistered = $true
        }
        RequestHandler = {
            param($Request)
            return [PSCustomObject]@{
                Status = "Accepted"
                Data = @{ Action = $Request.Action; CapturePath = $Request.CapturePath }
                Diagnostics = @()
            }
        }
    }

    $engineResult = & $startEngineCommand -ProjectRoot $tempRoot -Context $context

    Assert-JatServiceTest -Name "Engine starts all registered services successfully" -Test {
        if (-not $engineResult.Success) {
            throw ("Engine service startup failed: " + $engineResult.Error)
        }
        if (@($engineResult.Services).Count -ne 3) {
            throw "Expected Communication.Http, Communication.Chrome and Interface.GUI services."
        }
    }

    Assert-JatServiceTest -Name "HTTP communication is available before the GUI and routes allowlisted requests" -Test {
        if ($null -eq $script:HttpRequestResult -or $script:HttpRequestResult.Method -ne "Get") {
            throw "The GUI could not use the Engine-managed HTTP service."
        }
    }

    Assert-JatServiceTest -Name "Chrome communication starts before the GUI" -Test {
        if (-not $script:GuiStartCalled -or -not $script:ChromeWasRunningInGui) {
            throw "Chrome communication was not active when the GUI started."
        }
        if ($engineResult.Services[0].ServiceId -ne "Communication.Http" -or $engineResult.Services[1].ServiceId -ne "Communication.Chrome" -or $engineResult.Services[2].ServiceId -ne "Interface.GUI") {
            throw "Service startup order is incorrect."
        }
        if ($script:RegisteredHttpCommandName -ne "Invoke-JatHttpRequest") {
            throw "Communication.Http did not register its request command before GUI startup."
        }
    }

    Assert-JatServiceTest -Name "GUI module supplies the WPF window factory" -Test {
        if (-not $script:GuiWindowFactoryAvailable) {
            throw "Interface.GUI did not provide its main-window factory to the host."
        }
    }

    Assert-JatServiceTest -Name "Engine sends Chrome requests through the communication service" -Test {
        if ($script:EngineSendAcknowledgement -notmatch "queued") {
            throw "Engine did not receive a queued acknowledgement from the Chrome service."
        }
    }

    Assert-JatServiceTest -Name "Chrome request is received through the Engine-provided GUI callback" -Test {
        if ($null -eq $script:ReceivedChromeRequest -or $script:ReceivedChromeRequest.action -ne "capture") {
            throw "The GUI did not receive the Chrome capture request."
        }
        if ($script:ReceivedChromeRequest.path -ne "C:\JAT\capture.htm") {
            throw "The Chrome request payload was altered."
        }
    }

    Assert-JatServiceTest -Name "GUI requests are routed back through Engine" -Test {
        if ($null -eq $script:EngineRequestReceived -or $script:EngineRequestReceived.Status -ne "Accepted") {
            throw "Engine did not route the GUI request to the registered handler."
        }
        if ($script:EngineRequestReceived.Data.CapturePath -ne "C:\JAT\capture.htm") {
            throw "Engine request payload was not preserved."
        }
    }

    Assert-JatServiceTest -Name "HTTP service unregisters its command during Engine shutdown" -Test {
        if (-not $script:HttpCommandWasUnregistered -or $null -ne $script:RegisteredHttpCommand) {
            throw "HTTP service command was not unregistered during Engine shutdown."
        }
    }

    Assert-JatServiceTest -Name "Engine stops services in reverse lifecycle and releases Chrome pipe" -Test {
        if (-not $engineResult.ServicesStopped) {
            throw "Engine did not report successful service shutdown."
        }
        if ([JatChromePipeTransport]::IsRunning) {
            throw "Chrome named pipe server is still running."
        }
    }


}
finally {
    if ($null -ne $engine) {
        Remove-Module -Name $engine.Name -Force -ErrorAction SilentlyContinue
    }
    if ("JatChromePipeTransport" -as [type]) {
        [JatChromePipeTransport]::Stop()
    }
    if (Test-Path -LiteralPath $tempRoot) {
        Remove-Item -LiteralPath $tempRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

Write-Host ""
Write-Host "Result: $($script:Passed) passed, $($script:Failed) failed."
if ($script:Failures.Count -gt 0) {
    foreach ($failure in $script:Failures) { Write-Host $failure }
    exit 1
}
exit 0
