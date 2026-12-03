Set-StrictMode -Version Latest

function New-JatModuleResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$ModuleId,

        [Parameter()]
        [ValidateSet('Success', 'Partial', 'Failed', 'Skipped')]
        [string]$Status = 'Success',

        [Parameter()]
        [object]$Data = $null,

        [Parameter()]
        [string[]]$Diagnostics = @(),

        [Parameter()]
        [bool]$NeedsLegacyFallback = $false
    )

    $plainData = ConvertTo-JatPlainData -InputObject $Data

    return [PSCustomObject]@{
        ContractVersion      = 1
        ModuleId             = $ModuleId
        Status               = $Status
        Data                 = $plainData
        Diagnostics          = @($Diagnostics)
        NeedsLegacyFallback  = $NeedsLegacyFallback
        CompletedAt          = [DateTimeOffset]::Now.ToString('o')
    }
}


function ConvertTo-JatPlainData {
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [object]$InputObject,

        [Parameter()]
        [int]$Depth = 0
    )

    if ($Depth -gt 64) {
        throw "Profondeur maximale dépassée pendant la conversion des données."
    }

    if ($null -eq $InputObject) {
        return $null
    }

    # Types simples
    if (
        $InputObject -is [string] -or
        $InputObject -is [bool] -or
        $InputObject -is [int] -or
        $InputObject -is [long] -or
        $InputObject -is [double] -or
        $InputObject -is [decimal]
    ) {
        return $InputObject
    }

    if ($InputObject -is [DateTime]) {
        return $InputObject.ToString('o')
    }

    if ($InputObject -is [DateTimeOffset]) {
        return $InputObject.ToString('o')
    }

    if ($InputObject -is [Guid]) {
        return $InputObject.ToString()
    }

    if ($InputObject -is [Enum]) {
        return $InputObject.ToString()
    }

    if ($InputObject -is [Uri]) {
        return $InputObject.AbsoluteUri
    }

    if ($InputObject -is [byte[]]) {
        return [Convert]::ToBase64String($InputObject)
    }

    # Dictionnaires
    if ($InputObject -is [System.Collections.IDictionary]) {
        $result = [ordered]@{}

        foreach ($key in $InputObject.Keys) {
            $result[[string]$key] = ConvertTo-JatPlainData `
                -InputObject $InputObject[$key] `
                -Depth ($Depth + 1)
        }

        return $result
    }

    # Collections
    if (
        $InputObject -is [System.Collections.IEnumerable] -and
        $InputObject -isnot [string]
    ) {
        $result = [System.Collections.Generic.List[object]]::new()

        foreach ($item in $InputObject) {
            $result.Add(
                (ConvertTo-JatPlainData `
                    -InputObject $item `
                    -Depth ($Depth + 1))
            )
        }

        return ,@($result.ToArray())
    }

    # Objets PowerShell : seules leurs propriétés sont conservées.
    if ($InputObject -is [PSObject]) {
        $result = [ordered]@{}

        foreach ($property in $InputObject.PSObject.Properties) {
            if (
                $property.MemberType -notin @(
                    'NoteProperty',
                    'Property',
                    'AliasProperty',
                    'ScriptProperty'
                )
            ) {
                continue
            }

            if ($property.MemberType -eq 'ScriptProperty') {
                continue
            }

            $result[$property.Name] = ConvertTo-JatPlainData `
                -InputObject $property.Value `
                -Depth ($Depth + 1)
        }

        return $result
    }

    throw "Type de données non pris en charge dans le contrat JAT : $($InputObject.GetType().FullName)"
}


function Test-JatModuleResult {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Result
    )

    $requiredProperties = @(
        'ContractVersion',
        'ModuleId',
        'Status',
        'Data',
        'Diagnostics',
        'NeedsLegacyFallback'
    )

    foreach ($propertyName in $requiredProperties) {
        if ($null -eq $Result.PSObject.Properties[$propertyName]) {
            return $false
        }
    }

    if ($Result.ContractVersion -ne 1) {
        return $false
    }

    if ([string]::IsNullOrWhiteSpace([string]$Result.ModuleId)) {
        return $false
    }

    if ($Result.Status -notin @('Success', 'Partial', 'Failed', 'Skipped')) {
        return $false
    }

    return $true
}


function New-JatModuleCallRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$CallerModuleId,
        [Parameter(Mandatory)]
        [string]$TargetModuleId,
        [Parameter(Mandatory)]
        [string]$Operation,
        [Parameter()]
        [AllowNull()]
        [object]$Payload = $null,
        [Parameter()]
        [string]$RequestId = ([Guid]::NewGuid().ToString())
    )

    $request = [PSCustomObject]@{
        ContractVersion = 1
        RequestId = $RequestId
        CallerModuleId = $CallerModuleId
        TargetModuleId = $TargetModuleId
        Operation = $Operation
        Payload = ConvertTo-JatPlainData -InputObject $Payload
        CreatedAt = [DateTimeOffset]::Now.ToString('o')
    }

    if (-not (Test-JatModuleCallRequest -Request $request)) {
        throw 'Invalid JAT module call request.'
    }

    return $request
}


function Test-JatModuleCallRequest {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Request
    )

    $requiredProperties = @(
        'ContractVersion',
        'RequestId',
        'CallerModuleId',
        'TargetModuleId',
        'Operation',
        'Payload'
    )

    foreach ($propertyName in $requiredProperties) {
        if ($null -eq $Request.PSObject.Properties[$propertyName]) {
            return $false
        }
    }

    if ($Request.ContractVersion -ne 1) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Request.RequestId)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Request.CallerModuleId)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Request.TargetModuleId)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Request.Operation)) { return $false }

    $parsedGuid = [Guid]::Empty
    if (-not [Guid]::TryParse([string]$Request.RequestId, [ref]$parsedGuid)) {
        return $false
    }

    return $true
}


function New-JatModuleCallResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$RequestId,
        [Parameter(Mandatory)]
        [string]$TargetModuleId,
        [Parameter()]
        [ValidateSet('Success', 'Partial', 'Failed', 'Skipped', 'Rejected')]
        [string]$Status = 'Success',
        [Parameter()]
        [AllowNull()]
        [object]$Data = $null,
        [Parameter()]
        [string[]]$Diagnostics = @(),
        [Parameter()]
        [bool]$NeedsLegacyFallback = $false
    )

    $response = [PSCustomObject]@{
        ContractVersion = 1
        RequestId = $RequestId
        TargetModuleId = $TargetModuleId
        Status = $Status
        Data = ConvertTo-JatPlainData -InputObject $Data
        Diagnostics = @($Diagnostics)
        NeedsLegacyFallback = $NeedsLegacyFallback
        CompletedAt = [DateTimeOffset]::Now.ToString('o')
    }

    if (-not (Test-JatModuleCallResponse -Response $response)) {
        throw 'Invalid JAT module call response.'
    }

    return $response
}


function Test-JatModuleCallResponse {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [object]$Response
    )

    $requiredProperties = @(
        'ContractVersion',
        'RequestId',
        'TargetModuleId',
        'Status',
        'Data',
        'Diagnostics',
        'NeedsLegacyFallback'
    )

    foreach ($propertyName in $requiredProperties) {
        if ($null -eq $Response.PSObject.Properties[$propertyName]) {
            return $false
        }
    }

    if ($Response.ContractVersion -ne 1) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Response.RequestId)) { return $false }
    if ([string]::IsNullOrWhiteSpace([string]$Response.TargetModuleId)) { return $false }
    if ($Response.Status -notin @('Success', 'Partial', 'Failed', 'Skipped', 'Rejected')) { return $false }

    $parsedGuid = [Guid]::Empty
    if (-not [Guid]::TryParse([string]$Response.RequestId, [ref]$parsedGuid)) {
        return $false
    }

    return $true
}


Export-ModuleMember -Function @(
    'New-JatModuleResult'
    'ConvertTo-JatPlainData'
    'Test-JatModuleResult'
    'New-JatModuleCallRequest'
    'Test-JatModuleCallRequest'
    'New-JatModuleCallResponse'
    'Test-JatModuleCallResponse'
)