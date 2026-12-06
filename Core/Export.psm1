Set-StrictMode -Version Latest

function New-JatApplicationExportRows {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][object[]]$Rows,
        [Parameter(Mandatory)][scriptblock]$FormatDate
    )

    return @(
        foreach ($row in $Rows) {
            [PSCustomObject]@{
                Id = $row.Id
                Company = $row.Company
                JobTitle = $row.JobTitle
                Location = $row.Location
                Reference = $row.Reference
                PublishedDate = & $FormatDate ([string]$row.PublishedDate)
                CandidateDate = & $FormatDate ([string]$row.CandidateDate)
                Source = $row.Source
                Status = $row.Status
                RefusalBy = $row.RefusalBy
                ImportMethod = $row.ImportMethod
            }
        }
    )
}

function Export-JatApplicationsToExcel {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][object[]]$Rows,
        [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$Path,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$ExportCommand,
        [Parameter(Mandatory)][scriptblock]$FormatDate
    )

    if ($null -eq $Rows -or @($Rows).Count -eq 0) {
        throw 'There are no applications to export.'
    }

    $exportRows = @(New-JatApplicationExportRows -Rows $Rows -FormatDate $FormatDate)
    $exportRows | & $ExportCommand -Path $Path -WorksheetName 'Applications' -AutoSize -AutoFilter -FreezeTopRow -BoldTopRow -TableName 'Applications'
    return $Path
}

Export-ModuleMember -Function @('New-JatApplicationExportRows','Export-JatApplicationsToExcel')
