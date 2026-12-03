[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not $IsWindows) {
    throw 'GUI presentation smoke tests require Windows WPF.'
}

Add-Type -AssemblyName PresentationFramework
Add-Type -AssemblyName PresentationCore
Add-Type -AssemblyName WindowsBase

$projectRoot = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
Import-Module -Name (Join-Path $projectRoot 'Modules/Interface/GUI/GUI.psm1') -Force -ErrorAction Stop

$passed = 0
$failed = 0
$failures = [System.Collections.Generic.List[string]]::new()

function Assert-JatGuiPresentation {
    param([string]$Name, [scriptblock]$Test)
    try {
        & $Test
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    catch {
        $script:failed++
        $script:failures.Add($Name + ' : ' + $_.Exception.Message)
        Write-Host "[FAIL] $Name" -ForegroundColor Red
        Write-Host $_.Exception.Message
    }
}

$state = [PSCustomObject]@{ MainWindow = $null; ImportDialog = $null }
try {
    Assert-JatGuiPresentation 'Main WPF window XAML can be instantiated' {
        $state.MainWindow = New-JatMainWindow
        if ($null -eq $state.MainWindow -or $null -eq $state.MainWindow.FindName('ApplicationsGrid')) {
            throw 'Main window or ApplicationsGrid was not created.'
        }
    }

    Assert-JatGuiPresentation 'Import dialog XAML and GUI-owned controls can be instantiated' {
        if ($null -eq $state.MainWindow) { throw 'Main window prerequisite failed.' }
        $state.ImportDialog = New-JatDialog -DialogType Import -Owner $state.MainWindow
        if ($state.ImportDialog.Owner -ne $state.MainWindow) {
            throw 'Import dialog owner was not assigned by Interface.GUI.'
        }

        $controls = Get-JatImportDialogControls -Window $state.ImportDialog
        foreach ($name in @('Tabs','UrlBox','PasteBox','PasteUrlBox','FileBox','FileUrlBox','FetchButton','BrowseButton','SavedFolderText','PreviewBox','SaveButton','CancelButton')) {
            if ($null -eq $controls.$name) {
                throw "Import dialog control '$name' was not found."
            }
        }
    }

    Assert-JatGuiPresentation 'Manual-entry, edit and status dialog XAML can be instantiated' {
        $manual = New-JatDialog -DialogType ManualEntry
        $edit = New-JatDialog -DialogType EditApplication
        $status = New-JatDialog -DialogType Status
        if ($null -eq $manual.FindName('ManualJobTitle') -or
            $null -eq $edit.FindName('EditJobTitle') -or
            $null -eq $status.FindName('StatusCombo')) {
            throw 'One or more application dialog controls were not created.'
        }
    }
}
finally {
    if ($null -ne $state.ImportDialog) {
        try { $state.ImportDialog.Close() } catch { }
    }
    if ($null -ne $state.MainWindow) {
        try { $state.MainWindow.Close() } catch { }
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure }
    exit 1
}
exit 0
