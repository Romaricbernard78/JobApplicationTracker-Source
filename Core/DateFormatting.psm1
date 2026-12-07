Set-StrictMode -Version Latest

function ConvertTo-JatStorageDate {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$DateText,
        [switch]$AllowEmpty,
        [string]$FieldLabel = 'Date'
    )
    if ([string]::IsNullOrWhiteSpace($DateText)) {
        if ($AllowEmpty) { return '' }
        throw "$FieldLabel is required."
    }
    $normalizedDate = $DateText.Normalize([Text.NormalizationForm]::FormKC).Trim()
    $normalizedDate = $normalizedDate -replace '[\u00A0\u202F]', ' '
    $normalizedDate = $normalizedDate -replace '\s*/\s*', '/' -replace '\s*-\s*', '-'
    $formats = [string[]]@('dd/MM/yyyy', 'd/M/yyyy', 'dd-MM-yyyy', 'd-M-yyyy', 'yyyy-MM-dd')
    $parsed = [datetime]::MinValue
    $valid = $false
    foreach ($format in $formats) {
        try {
            $parsed = [datetime]::ParseExact($normalizedDate,$format,[Globalization.CultureInfo]::GetCultureInfo('fr-FR'),[Globalization.DateTimeStyles]::None)
            $valid = $true
            break
        } catch [System.FormatException] {
            # Try the next explicitly supported format.
        }
    }
    if (-not $valid) { throw "$FieldLabel must use the French format dd/MM/yyyy (for example 04/11/2026)." }
    return $parsed.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
}

function ConvertTo-JatFrenchDisplayDate {
    [CmdletBinding()]
    param([AllowNull()][string]$DateText)
    if ([string]::IsNullOrWhiteSpace($DateText)) { return '' }
    $normalizedDate = $DateText.Normalize([Text.NormalizationForm]::FormKC).Trim()
    $formats = [string[]]@('yyyy-MM-dd', 'dd/MM/yyyy', 'd/M/yyyy', 'dd-MM-yyyy', 'd-M-yyyy')
    foreach ($format in $formats) {
        try {
            $parsed = [datetime]::ParseExact($normalizedDate,$format,[Globalization.CultureInfo]::GetCultureInfo('fr-FR'),[Globalization.DateTimeStyles]::None)
            return $parsed.ToString('dd/MM/yyyy',[Globalization.CultureInfo]::GetCultureInfo('fr-FR'))
        } catch [System.FormatException] {
            # Try the next supported storage/display format.
        }
    }
    return $DateText
}

Export-ModuleMember -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
