Set-StrictMode -Version Latest

function Start-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $startGui = $Context['StartGui']
    if ($startGui -isnot [scriptblock]) {
        throw 'Interface.GUI requires a StartGui callback supplied by the application host.'
    }

    $receiveChromeRequest = $Context['ReceiveChromeRequest']
    $submitEngineRequest = $Context['SubmitEngineRequest']
    if ($receiveChromeRequest -isnot [scriptblock]) {
        throw 'Interface.GUI requires an Engine-mediated Chrome request receiver.'
    }
    if ($submitEngineRequest -isnot [scriptblock]) {
        throw 'Interface.GUI requires an Engine request submission callback.'
    }

    $script:JatGuiRunning = $true
    $guiContext = @{
        ReceiveChromeRequest = $receiveChromeRequest
        SubmitEngineRequest = $submitEngineRequest
        PipeName = [string]$Context['PipeName']
        ProjectRoot = [string]$Context['ProjectRoot']
    }

    try {
        $result = & $startGui -GuiContext $guiContext
        return [PSCustomObject]@{
            ServiceId = 'Interface.GUI'
            Status = 'Stopped'
            Result = $result
        }
    }
    finally {
        $script:JatGuiRunning = $false
    }
}

function Stop-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $stopGui = $Context['StopGui']
    if ($stopGui -is [scriptblock]) {
        & $stopGui
    }
    $script:JatGuiRunning = $false
}

function Test-JatGuiServiceRunning {
    [CmdletBinding()]
    param()
    return [bool]$script:JatGuiRunning
}

Export-ModuleMember -Function @(
    'Start-JatService',
    'Stop-JatService',
    'Test-JatGuiServiceRunning'
)
