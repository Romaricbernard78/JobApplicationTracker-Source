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
$script:ChromeWasRunningInGui = $false
$script:ReceivedChromeRequest = $null
$script:EngineRequestReceived = $null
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
    $guiPath = Join-Path $tempRoot "Modules/Interface/GUI"
    New-Item -ItemType Directory -Path $corePath -Force | Out-Null
    New-Item -ItemType Directory -Path $chromePath -Force | Out-Null
    New-Item -ItemType Directory -Path $guiPath -Force | Out-Null

    foreach ($fileName in @("Engine.psm1", "HierarchicalExecutor.psm1", "ModuleManager.psm1", "Contracts.psm1")) {
        Copy-Item -LiteralPath (Join-Path $sourceRoot ("Core/" + $fileName)) -Destination (Join-Path $corePath $fileName) -Force
    }
    Copy-Item -LiteralPath (Join-Path $sourceRoot "Modules/Communication/Chrome/Chrome.psm1") -Destination (Join-Path $chromePath "Chrome.psm1") -Force
    Copy-Item -LiteralPath (Join-Path $sourceRoot "Modules/Interface/GUI/GUI.psm1") -Destination (Join-Path $guiPath "GUI.psm1") -Force

    $registry = @{
        SchemaVersion = 2
        Modules = @(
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
                Dependencies = @("Communication.Chrome")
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
            $script:ChromeWasRunningInGui = [JatChromePipeTransport]::IsRunning

            $payload = ConvertTo-Json -InputObject @{ action = "capture"; path = "C:\JAT\capture.htm" } -Compress
            $acknowledgement = [JatChromePipeTransport]::Send($GuiContext.PipeName, $payload, 3000)
            $script:ReceivedChromeRequest = & $GuiContext.ReceiveChromeRequest
            $script:EngineRequestReceived = & $GuiContext.SubmitEngineRequest -Request @{
                Action = "AnalyzeCapture"
                CapturePath = "C:\JAT\capture.htm"
            }

            return [PSCustomObject]@{
                Acknowledgement = $acknowledgement
            }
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

    Assert-JatServiceTest -Name "Engine starts both registered services successfully" -Test {
        if (-not $engineResult.Success) {
            throw ("Engine service startup failed: " + $engineResult.Error)
        }
        if (@($engineResult.Services).Count -ne 2) {
            throw "Expected Communication.Chrome and Interface.GUI services."
        }
    }

    Assert-JatServiceTest -Name "Chrome communication starts before the GUI" -Test {
        if (-not $script:GuiStartCalled -or -not $script:ChromeWasRunningInGui) {
            throw "Chrome communication was not active when the GUI started."
        }
        if ($engineResult.Services[0].ServiceId -ne "Communication.Chrome" -or $engineResult.Services[1].ServiceId -ne "Interface.GUI") {
            throw "Service startup order is incorrect."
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

    Assert-JatServiceTest -Name "Engine stops services in reverse lifecycle and releases Chrome pipe" -Test {
        if (-not $engineResult.ServicesStopped) {
            throw "Engine did not report successful service shutdown."
        }
        if ([JatChromePipeTransport]::IsRunning) {
            throw "Chrome named pipe server is still running."
        }
    }

    $chromeModulePath = Join-Path $tempRoot "Modules/Communication/Chrome/Chrome.psm1"
    $chromeModule = Import-Module -Name $chromeModulePath -Force -PassThru
    $chromeStartCommand = $chromeModule.ExportedCommands["Start-JatService"]
    & $chromeStartCommand -Context @{} | Out-Null
    $sendEngineMessageCommand = $engine.ExportedCommands["Send-JatEngineChromeMessage"]
    $engineSendAcknowledgement = & $sendEngineMessageCommand -Message @{ action = "activate" } -ProjectRoot $tempRoot
    $engineSentRawMessage = [JatChromePipeTransport]::Dequeue()
    $engineSentMessage = ConvertFrom-Json -InputObject $engineSentRawMessage -ErrorAction Stop
    [JatChromePipeTransport]::Stop()

    Assert-JatServiceTest -Name "A secondary application instance sends activation through Engine" -Test {
        if ($engineSendAcknowledgement -notmatch "queued") {
            throw "Engine did not receive a queued acknowledgement from the Chrome service."
        }
        if ($engineSentMessage.action -ne "activate") {
            throw "Engine did not forward the activation request to the Chrome pipe."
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
