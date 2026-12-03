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

$mainWindow = $null
$importDialog = $null
try {
    Assert-JatGuiPresentation 'Main WPF window XAML can be instantiated' {
        $mainWindow = New-JatMainWindow
        if ($null -eq $mainWindow -or $null -eq $mainWindow.FindName('ApplicationsGrid')) {
            throw 'Main window or ApplicationsGrid was not created.'
        }
    }

    Assert-JatGuiPresentation 'Import dialog XAML and GUI-owned controls can be instantiated' {
        if ($null -eq $mainWindow) { throw 'Main window prerequisite failed.' }
        $importDialog = New-JatDialog -DialogType Import -Owner $mainWindow
        if ($importDialog.Owner -ne $mainWindow) {
            throw 'Import dialog owner was not assigned by Interface.GUI.'
        }

        $controls = Get-JatImportDialogControls -Window $importDialog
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
    if ($null -ne $importDialog) {
        try { $importDialog.Close() } catch { }
    }
    if ($null -ne $mainWindow) {
        try { $mainWindow.Close() } catch { }
    }
}

Write-Host ''
Write-Host "Result: $passed passed, $failed failed."
if ($failures.Count -gt 0) {
    foreach ($failure in $failures) { Write-Host $failure }
    exit 1
}
exit 0
