Set-StrictMode -Version Latest

function Get-JatArchiveCompanyFolderName {
    [CmdletBinding()]
    param([AllowNull()][string]$Company)
    if ([string]::IsNullOrWhiteSpace($Company)) { return 'entreprise_inconnue' }

    $normalized = $Company.Trim().Normalize([Text.NormalizationForm]::FormD)
    $builder = [System.Text.StringBuilder]::new()
    foreach ($character in $normalized.ToCharArray()) {
        $category = [Globalization.CharUnicodeInfo]::GetUnicodeCategory($character)
        if ($category -eq [Globalization.UnicodeCategory]::NonSpacingMark) { continue }
        if ([char]::IsLetterOrDigit($character)) {
            [void]$builder.Append([char]::ToLowerInvariant($character))
        } elseif ($builder.Length -gt 0 -and $builder[$builder.Length - 1] -ne '_') {
            [void]$builder.Append('_')
        }
    }

    $folder = $builder.ToString().Trim('_')
    if ([string]::IsNullOrWhiteSpace($folder)) { return 'entreprise_inconnue' }
    if ($folder.Length -gt 80) { $folder = $folder.Substring(0, 80).TrimEnd('_') }
    if ($folder -match '^(con|prn|aux|nul|com[1-9]|lpt[1-9])$') { $folder += '_' }
    return $folder
}

function Get-JatArchivedPostingPath {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ArchiveRoot,
        [Parameter(Mandatory)][string]$SourceFolder,
        [AllowNull()][string]$Company,
        [Parameter(Mandatory)][string]$FileName,
        [Parameter(Mandatory)][System.Management.Automation.CommandInfo]$DestinationResolverCommand
    )

    $companyFolder = Get-JatArchiveCompanyFolderName -Company $Company
    $archivePath = & $DestinationResolverCommand -ArchiveRoot $ArchiveRoot -SourceFolder $SourceFolder -CompanyFolder $companyFolder -FileName $FileName
    $directory = Split-Path -Parent $archivePath
    New-Item -ItemType Directory -Path $directory -Force | Out-Null
    return $archivePath
}

Export-ModuleMember -Function @('Get-JatArchiveCompanyFolderName','Get-JatArchivedPostingPath')
