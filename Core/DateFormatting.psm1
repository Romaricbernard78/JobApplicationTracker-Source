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

function ConvertFrom-JatFranceTravailRelativeDate {
    [CmdletBinding()]
    param(
        [AllowNull()][string]$Description,
        [AllowNull()][string]$CapturedAt
    )

    if ([string]::IsNullOrWhiteSpace($Description)) { return '' }

    # Use page-level description metadata only, never similar-job cards.
    $match = [regex]::Match(
        $Description,
        '(?i)offre\s+publiée\s+(?<relative>aujourd.hui|hier|il\s+y\s+a\s+\d+\s+(?:minute|heure|jour|semaine|mois|an)s?)'
    )
    if (-not $match.Success) { return '' }

    $captureDate = [datetime]::Now
    if (-not [string]::IsNullOrWhiteSpace($CapturedAt)) {
        try { $captureDate = ([datetimeoffset]::Parse($CapturedAt)).LocalDateTime }
        catch { $captureDate = [datetime]::Now }
    }

    $relative = $match.Groups['relative'].Value
    if ($relative -match '(?i)^aujourd.hui -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate','ConvertFrom-JatFranceTravailRelativeDate')
) {
        return $captureDate.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    }
    if ($relative -match '(?i)^hier -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
) {
        return $captureDate.Date.AddDays(-1).ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    }
    if ($relative -match '(?i)il\s+y\s+a\s+(?<count>\d+)\s+(?<unit>minute|heure|jour|semaine|mois|an)') {
        $count = [int]$matches.count
        switch -Regex ($matches.unit.ToLowerInvariant()) {
            '^minute -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
  { $date = $captureDate.AddMinutes(-$count); break }
            '^heure -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
   { $date = $captureDate.AddHours(-$count); break }
            '^jour -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
    { $date = $captureDate.AddDays(-$count); break }
            '^semaine -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
 { $date = $captureDate.AddDays(-7 * $count); break }
            '^mois -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
    { $date = $captureDate.AddMonths(-$count); break }
            '^an -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
      { $date = $captureDate.AddYears(-$count); break }
            default { return '' }
        }
        return $date.ToString('yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture)
    }
    return ''
}

Export-ModuleMember -Function @('ConvertTo-JatStorageDate','ConvertTo-JatFrenchDisplayDate')
