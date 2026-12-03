[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) {
    throw 'Chrome modal-queue integration tests require Windows WPF.'
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module -Name (Join-Path $projectRoot 'Modules/Interface/GUI/GUI.psm1') -Force -ErrorAction Stop

$state = [PSCustomObject]@{
    Queue = [System.Collections.Generic.Queue[object]]::new()
    ReceiveCount = 0
    ProcessedCount = 0
    TimedOut = $false
    Pump = $null
}

$mainWindow = $null
$modalWindow = $null
$modalCloseTimer = $null
$completionTimer = $null
$timeoutTimer = $null

try {
    $state.Queue.Enqueue([PSCustomObject]@{
        action = 'capture'
        path = 'C:\JAT-Test\queued-capture.htm'
    })

    $mainWindow = New-JatMainWindow
    $mainWindow.Opacity = 0
    $mainWindow.ShowInTaskbar = $false
    $mainWindow.Show()

    $receiveRequest = {
        $state.ReceiveCount++
        if ($state.Queue.Count -gt 0) {
            return $state.Queue.Dequeue()
        }
        return $null
    }.GetNewClosure()

    $canProcess = { return $true }

    $onCapture = {
        param($request)
        if ($request.action -ne 'capture') {
            throw 'The resumed request pump returned an unexpected action.'
        }
        $state.ProcessedCount++
        Stop-JatChromeRequestPump -Timer $state.Pump
    }.GetNewClosure()

    $state.Pump = Start-JatChromeRequestPump -Window $mainWindow -ReceiveRequest $receiveRequest -CanProcess $canProcess -OnCapture $onCapture -IntervalMilliseconds 50

    $modalWindow = New-JatDialog -DialogType Status -Owner $mainWindow
    $modalWindow.ShowInTaskbar = $false
    $modalCloseTimer = [System.Windows.Threading.DispatcherTimer]::new()
    $modalCloseTimer.Interval = [TimeSpan]::FromMilliseconds(700)
    $modalCloseTimer.Add_Tick({
        $modalCloseTimer.Stop()
        $modalWindow.Close()
    }.GetNewClosure())

    $openModal = {
        $modalCloseTimer.Start()
    }.GetNewClosure()

    Show-JatModalDialog -Window $modalWindow -OnOpening $openModal | Out-Null

    if ($state.ReceiveCount -ne 0) {
        throw 'Chrome request pump dequeued a capture while a modal dialog was open.'
    }
    if ($state.Queue.Count -ne 1) {
        throw 'The queued capture was not preserved while the modal dialog was open.'
    }

    $frame = [System.Windows.Threading.DispatcherFrame]::new()
    $completionTimer = [System.Windows.Threading.DispatcherTimer]::new()
    $completionTimer.Interval = [TimeSpan]::FromMilliseconds(50)
    $completionTimer.Add_Tick({
        if ($state.ProcessedCount -gt 0) {
            $completionTimer.Stop()
            $frame.Continue = $false
            return
        }

        if ($state.TimedOut) {
            $completionTimer.Stop()
            $frame.Continue = $false
        }
    }.GetNewClosure())

    $timeoutTimer = [System.Windows.Threading.DispatcherTimer]::new()
    $timeoutTimer.Interval = [TimeSpan]::FromSeconds(5)
    $timeoutTimer.Add_Tick({
        $state.TimedOut = $true
        $timeoutTimer.Stop()
    }.GetNewClosure())

    $completionTimer.Start()
    $timeoutTimer.Start()
    [System.Windows.Threading.Dispatcher]::PushFrame($frame)
    $completionTimer.Stop()
    $timeoutTimer.Stop()

    if ($state.TimedOut -or $state.ProcessedCount -ne 1 -or $state.ReceiveCount -ne 1 -or $state.Queue.Count -ne 0) {
        throw ('Capture did not resume exactly once after the modal dialog closed. Received={0}; Processed={1}; Queued={2}; TimedOut={3}' -f $state.ReceiveCount, $state.ProcessedCount, $state.Queue.Count, $state.TimedOut)
    }

    Write-Host '[PASS] Capture remains queued while a WPF modal dialog is open.'
    Write-Host '[PASS] Capture is dequeued and processed once after the modal dialog closes.'
    Write-Host 'Result: 2 passed, 0 failed.'
}
finally {
    if ($null -ne $modalCloseTimer) { $modalCloseTimer.Stop() }
    if ($null -ne $completionTimer) { $completionTimer.Stop() }
    if ($null -ne $timeoutTimer) { $timeoutTimer.Stop() }
    if ($null -ne $state.Pump) { Stop-JatChromeRequestPump -Timer $state.Pump }
    if ($null -ne $modalWindow) {
        try { $modalWindow.Close() } catch { }
    }
    if ($null -ne $mainWindow) {
        try { $mainWindow.Close() } catch { }
    }
}
