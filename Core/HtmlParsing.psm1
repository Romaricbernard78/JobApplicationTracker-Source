Set-StrictMode -Version Latest

function Get-JatMetaByName {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Name)) { return '' }
    $metaTags = [regex]::Matches($Html, '<meta\b[^>]*>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    foreach ($metaTag in $metaTags) {
        $tag = $metaTag.Value
        $nameMatch = [regex]::Match($tag, '(?i)\bname\s*=\s*["''](?<value>[^"'']+)["'']')
        if (-not $nameMatch.Success -or $nameMatch.Groups['value'].Value -ine $Name) { continue }
        $contentMatch = [regex]::Match($tag, '(?i)\bcontent\s*=\s*["''](?<value>[^"'']*)["'']')
        if ($contentMatch.Success) {
            return [System.Net.WebUtility]::HtmlDecode($contentMatch.Groups['value'].Value.Trim())
        }
    }
    return ''
}

function Get-JatMetaContent {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [AllowEmptyString()][string]$Pattern
    )
    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Pattern)) { return '' }
    $match = [regex]::Match(
        $Html,
        $Pattern,
        [System.Text.RegularExpressions.RegexOptions]::IgnoreCase -bor [System.Text.RegularExpressions.RegexOptions]::Singleline
    )
    if ($match.Success) {
        return [System.Net.WebUtility]::HtmlDecode($match.Groups[1].Value.Trim())
    }
    return ''
}

function Get-JatCanonicalUrlFromHtml {
    [CmdletBinding()]
    param([AllowEmptyString()][string]$Html)

    $url = Get-JatMetaContent -Html $Html -Pattern '<meta\b[^>]*(?:property|name)=["'']og:url["''][^>]*content=["''](.*?)["'']'
    if (-not $url) {
        $url = Get-JatMetaContent -Html $Html -Pattern '<meta\b[^>]*content=["''](.*?)["''][^>]*(?:property|name)=["'']og:url["'']'
    }
    if (-not $url) {
        $url = Get-JatMetaContent -Html $Html -Pattern '<link\b[^>]*rel=["'']canonical["''][^>]*href=["''](.*?)["'']'
    }
    if (-not $url) {
        $url = Get-JatMetaContent -Html $Html -Pattern '<link\b[^>]*href=["''](.*?)["''][^>]*rel=["'']canonical["'']'
    }
    if ($url) {
        try {
            $parsed = [uri]$url
            if ($parsed.IsAbsoluteUri -and $parsed.Scheme -in @('http','https')) { return $parsed.AbsoluteUri }
        } catch { }
    }
    return ''
}

function Repair-JatMojibake {
    [CmdletBinding()]
    param([AllowNull()][AllowEmptyString()][object]$Text)
    if ($null -eq $Text) { return $null }
    $Text = [string]$Text
    if ($Text.Length -eq 0) { return [string]::Empty }

    # Keep the source file ASCII-safe and preserve the legacy replacement order.
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A9), [string][char]0x00E9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A8), [string][char]0x00E8)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AA), [string][char]0x00EA)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AB), [string][char]0x00EB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A0), [string][char]0x00E0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A2), [string][char]0x00E2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AE), [string][char]0x00EE)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00AF), [string][char]0x00EF)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B4), [string][char]0x00F4)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B6), [string][char]0x00F6)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00B9), [string][char]0x00F9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BB), [string][char]0x00FB)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00BC), [string][char]0x00FC)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x00A7), [string][char]0x00E7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2030), [string][char]0x00C9)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x20AC), [string][char]0x00C0)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x2021), [string][char]0x00C7)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201A), [string][char]0x00C2)
    $Text = $Text.Replace(([string][char]0x00C3 + [char]0x201D), [string][char]0x00D4)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x2122), [string][char]0x2019)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x0153), [string][char]0x201C)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x009D), [string][char]0x201D)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201C), [string][char]0x2013)
    $Text = $Text.Replace(([string][char]0x00E2 + [char]0x20AC + [char]0x201D), [string][char]0x2014)
    return $Text
}

function Get-JatDataCyText {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Name)) { return '' }
    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-cy\s*=\s*["'']?' + $escapedName + '(?:["'']|(?=\s|>)))[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }

    $value = [regex]::Replace($match.Groups['value'].Value, '<[^>]+>', ' ')
    $value = [System.Net.WebUtility]::HtmlDecode($value)
    return [regex]::Replace($value, '\s+', ' ').Trim()
}

function Get-JatDataTagText {
    [CmdletBinding()]
    param(
        [AllowEmptyString()][string]$Html,
        [Parameter(Mandatory)][string]$Name
    )

    if ([string]::IsNullOrWhiteSpace($Html) -or [string]::IsNullOrWhiteSpace($Name)) { return '' }
    $escapedName = [regex]::Escape($Name)
    $pattern = '(?is)<(?<tag>[a-z][a-z0-9:-]*)\b(?=[^>]*\bdata-tag\s*=\s*["'']' + $escapedName + '["''])[^>]*>(?<value>.*?)</\k<tag>\s*>'
    $match = [regex]::Match($Html, $pattern)
    if (-not $match.Success) { return '' }

    $value = [regex]::Replace($match.Groups['value'].Value, '<[^>]+>', ' ')
    $value = [System.Net.WebUtility]::HtmlDecode($value)
    return [regex]::Replace($value, '\s+', ' ').Trim()
}

Export-ModuleMember -Function @(
    'Get-JatMetaByName',
    'Get-JatMetaContent',
    'Get-JatCanonicalUrlFromHtml',
    'Repair-JatMojibake',
    'Get-JatDataCyText',
    'Get-JatDataTagText'
)
