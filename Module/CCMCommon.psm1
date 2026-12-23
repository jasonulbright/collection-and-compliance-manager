<#
.SYNOPSIS
    Core module for Collection and Compliance Manager with Offline WQL Editor.

.DESCRIPTION
    Import this module to get:
      - Structured logging and ConfigMgr site connection management by using the
        vendored SuiteCommon module (Lib\SuiteCommon)
      - Device collection queries and CRUD operations
      - Membership management (direct, query, include, exclude rules)
      - WQL query validation and preview
      - Template loading and parameter expansion
      - Export to CSV and HTML

.EXAMPLE
    Import-Module "$PSScriptRoot\Module\CCMCommon.psd1" -Force
    Initialize-Logging -LogPath "C:\temp\collmgr.log"
    Connect-CMSite -SiteCode 'MCM' -SMSProvider 'sccm01.contoso.com'
#>

# ---------------------------------------------------------------------------
# Shared core (vendored SuiteCommon)
# ---------------------------------------------------------------------------
# Logging (Initialize-Logging, Write-Log), CM connection (Connect-CMSite,
# Disconnect-CMSite, Test-CMConnection, Get-CMConnectionInfo), and settings
# persistence come from the vendored copy at Lib\SuiteCommon\. -Global makes
# the functions resolvable from the shell script and from this module alike;
# the guard keeps a -Force reimport of this module (the background runspace
# does one) from resetting SuiteCommon state mid-session.
if (-not (Get-Module SuiteCommon)) {
    Import-Module (Join-Path $PSScriptRoot '..\Lib\SuiteCommon\SuiteCommon.psd1') -Global -DisableNameChecking
}

# The folder of this tool (the parent of Module\). Catalog scripts must stay under it.
$script:CcmToolRoot = Split-Path -Parent $PSScriptRoot

# ---------------------------------------------------------------------------
# Folder hierarchy (SMS_ObjectContainerNode + SMS_ObjectContainerItem)
# ---------------------------------------------------------------------------
# The CM console's left-tree folders for device collections live in
# SMS_ObjectContainerNode rows where ObjectType = 5000. Each collection's
# folder placement lives in SMS_ObjectContainerItem (InstanceKey =
# CollectionID, ObjectType = 5000, ContainerNodeID = folder). Collections
# absent from SMS_ObjectContainerItem live at the tree root.

function Get-CMCollectionFolderTree {
    <#
    .SYNOPSIS
        Returns the device-collection folder hierarchy as flat PSCustomObjects
        (FolderID, Name, ParentID). ParentID = 0 means the folder lives at
        the tree root.
    #>
    param(
        [Parameter(Mandatory)][string]$SMSProvider,
        [Parameter(Mandatory)][string]$SiteCode
    )

    $namespace = "root\sms\site_$SiteCode"
    Write-Log "Querying folder tree from $SMSProvider\$namespace..."

    $folders = @(
        Get-CimInstance -ComputerName $SMSProvider -Namespace $namespace `
            -ClassName SMS_ObjectContainerNode `
            -Filter 'ObjectType = 5000' -ErrorAction Stop |
        ForEach-Object {
            [PSCustomObject]@{
                FolderID = [int]$_.ContainerNodeID
                Name     = [string]$_.Name
                ParentID = [int]$_.ParentContainerNodeID
            }
        }
    )

    Write-Log "Found $(@($folders).Count) collection folders"
    # Return the flat list (no leading-comma wrap): callers do @(Get-CMCollectionFolderTree).
    # A ',$folders' here makes that @() a 1-element array holding the whole folder array,
    # which later crashes `[int]$f.FolderID` in the refresh completion (folder = an array).
    return $folders
}

function Get-CMCollectionFolderMap {
    <#
    .SYNOPSIS
        Returns @{ CollectionID -> ContainerNodeID } for every device collection
        that has been moved into a folder. Collections absent from this map
        live at the tree root (FolderID = 0).
    #>
    param(
        [Parameter(Mandatory)][string]$SMSProvider,
        [Parameter(Mandatory)][string]$SiteCode
    )

    $namespace = "root\sms\site_$SiteCode"
    Write-Log "Querying folder assignments from $SMSProvider\$namespace..."

    $items = @(
        Get-CimInstance -ComputerName $SMSProvider -Namespace $namespace `
            -ClassName SMS_ObjectContainerItem `
            -Filter 'ObjectType = 5000' -ErrorAction Stop
    )

    $map = @{}
    foreach ($i in $items) {
        $map[[string]$i.InstanceKey] = [int]$i.ContainerNodeID
    }

    Write-Log "Mapped $(@($map.Keys).Count) collections to folders"
    return $map
}

# ---------------------------------------------------------------------------
# Collection Queries
# ---------------------------------------------------------------------------

function Get-AllDeviceCollections {
    <#
    .SYNOPSIS
        Returns all device collections with summary properties, from one bulk query.
    .DESCRIPTION
        One SELECT of plain columns returns the whole list (name, id, member count, limiting
        collection, refresh type, comment). Get-CMDeviceCollection makes one provider round trip
        for each collection to fill the lazy properties; at 2,000 collections that took 89 s on
        the lab LAN and minutes over a WAN. The rules are not read here: Get-CollectionRuleSet
        reads them for one collection, when it is needed.
    #>
    Write-Log "Querying all device collections (one bulk query)..."

    $query = 'SELECT CollectionID, Name, MemberCount, LimitToCollectionID, LimitToCollectionName, RefreshType, Comment FROM SMS_Collection WHERE CollectionType = 2'
    $collections = @(Invoke-CMWmiQuery -Query $query -Option Fast -ErrorAction Stop)

    $results = foreach ($c in $collections) {
        [PSCustomObject]@{
            CollectionID       = $c.CollectionID
            Name               = $c.Name
            MemberCount        = [int]$c.MemberCount
            LimitToCollectionName = $c.LimitToCollectionName
            LimitToCollectionID   = $c.LimitToCollectionID
            Comment            = $c.Comment
            RefreshType        = switch ([int]$c.RefreshType) {
                1 { 'Manual' }
                2 { 'Periodic' }
                4 { 'Continuous' }
                6 { 'Both' }
                default { "Unknown ($($c.RefreshType))" }
            }
            IsBuiltIn          = $c.CollectionID -like 'SMS*'
        }
    }

    Write-Log "Found $(@($results).Count) device collections"
    return $results
}

function ConvertTo-CollectionRuleSet {
    <#
    .SYNOPSIS
        Sorts the membership rules of one collection into direct, query, include and exclude lists.
    #>
    param([AllowNull()]$Rules)

    $direct  = New-Object 'System.Collections.Generic.List[object]'
    $query   = New-Object 'System.Collections.Generic.List[object]'
    $include = New-Object 'System.Collections.Generic.List[object]'
    $exclude = New-Object 'System.Collections.Generic.List[object]'

    foreach ($r in @($Rules)) {
        if ($null -eq $r) { continue }
        $typeName = $null
        try { $typeName = [string]$r.SmsProviderObjectPath } catch { $typeName = $null }
        if (-not $typeName) {
            try { $typeName = $r.GetType().Name } catch { continue }
        }
        switch -Wildcard ($typeName) {
            '*RuleDirect*' {
                $direct.Add([PSCustomObject]@{ Name = $r.RuleName; ResourceID = $r.ResourceID; Domain = '' })
            }
            '*RuleQuery*' {
                $query.Add([PSCustomObject]@{ RuleName = $r.RuleName; QueryExpression = $r.QueryExpression })
            }
            '*RuleIncludeCollection*' {
                $include.Add([PSCustomObject]@{ IncludeCollectionName = $r.RuleName; IncludeCollectionID = $r.IncludeCollectionID })
            }
            '*RuleExcludeCollection*' {
                $exclude.Add([PSCustomObject]@{ ExcludeCollectionName = $r.RuleName; ExcludeCollectionID = $r.ExcludeCollectionID })
            }
        }
    }

    return @{
        Direct  = $direct.ToArray()
        Query   = $query.ToArray()
        Include = $include.ToArray()
        Exclude = $exclude.ToArray()
    }
}

function Get-CollectionRuleSet {
    <#
    .SYNOPSIS
        Reads the membership rules of one collection (one provider round trip) and sorts them.
    #>
    param([Parameter(Mandatory)][string]$CollectionId)

    # One SELECT of the one collection. The read is not lazy: a lazy read leaves CollectionRules empty, so no rule would show.
    # The rules are read here, when needed, not for every collection at once.
    $safeId = $CollectionId.Replace("'", "''")
    $c = @(Invoke-CMWmiQuery -Query ("SELECT * FROM SMS_Collection WHERE CollectionID = '{0}'" -f $safeId) -ErrorAction Stop) | Select-Object -First 1
    $rules = @()
    if ($c) { try { $rules = @($c.CollectionRules) } catch { $rules = @() } }
    return ConvertTo-CollectionRuleSet -Rules $rules
}

function Get-CollectionDetail {
    <#
    .SYNOPSIS
        Returns detailed info for a single collection including rule counts.
    #>
    param(
        [Parameter(Mandatory)][string]$CollectionId
    )

    $c = Get-CMDeviceCollection -CollectionId $CollectionId -ErrorAction Stop
    if (-not $c) { return $null }

    $queryRules = @(Get-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -ErrorAction SilentlyContinue)

    return [PSCustomObject]@{
        CollectionID          = $c.CollectionID
        Name                  = $c.Name
        MemberCount           = [int]$c.MemberCount
        LimitToCollectionName = $c.LimitToCollectionName
        Comment               = $c.Comment
        RefreshType           = [int]$c.RefreshType
        QueryRuleCount        = $queryRules.Count
        QueryRules            = $queryRules
        IsBuiltIn             = $c.CollectionID -like 'SMS*'
    }
}

function Get-CollectionQueryRules {
    <#
    .SYNOPSIS
        Returns all query membership rules for a collection.
    #>
    param(
        [Parameter(Mandatory)][string]$CollectionId
    )

    Write-Log "Getting query rules for collection $CollectionId..."

    $rules = Get-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -ErrorAction Stop

    $results = foreach ($r in $rules) {
        [PSCustomObject]@{
            RuleName        = $r.RuleName
            QueryExpression = $r.QueryExpression
        }
    }

    Write-Log "Found $(@($results).Count) query rules"
    return $results
}

function Get-CollectionMembers {
    <#
    .SYNOPSIS
        Returns current members of a collection.
    #>
    param(
        [Parameter(Mandatory)][string]$CollectionId
    )

    Write-Log "Getting members of collection $CollectionId..."

    $members = Get-CMCollectionMember -CollectionId $CollectionId -ErrorAction Stop

    $results = foreach ($m in $members) {
        [PSCustomObject]@{
            Name       = $m.Name
            ResourceID = $m.ResourceID
            Domain     = $m.Domain
            IsClient   = $m.IsClient
            IsActive   = $m.IsActive
        }
    }

    Write-Log "Found $(@($results).Count) members"
    return $results
}

# ---------------------------------------------------------------------------
# Collection CRUD
# ---------------------------------------------------------------------------
# Every function below supports -WhatIf. Under -WhatIf it changes nothing and
# returns $null, or $false where the function returns a success flag.

function New-ManagedCollection {
    <#
    .SYNOPSIS
        Creates a new device collection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$Name,
        [Parameter(Mandatory)][string]$LimitingCollectionName,
        [string]$Comment = '',
        [ValidateSet('Manual', 'Periodic', 'Continuous', 'Both')]
        [string]$RefreshType = 'Both'
    )

    $rtMap = @{ 'Manual' = 1; 'Periodic' = 2; 'Continuous' = 4; 'Both' = 6 }
    $rtValue = $rtMap[$RefreshType]

    if (-not $PSCmdlet.ShouldProcess($Name, "Create device collection limited to '$LimitingCollectionName'")) { return }
    Write-Log "Creating collection '$Name' (limiting: '$LimitingCollectionName', refresh: $RefreshType)..."

    $params = @{
        Name                   = $Name
        LimitingCollectionName = $LimitingCollectionName
        RefreshType            = $rtValue
        ErrorAction            = 'Stop'
    }
    if ($Comment) { $params['Comment'] = $Comment }

    # For Periodic or Both, add a 7-day refresh schedule
    if ($rtValue -in 2, 6) {
        $schedule = New-CMSchedule -RecurInterval Days -RecurCount 7
        $params['RefreshSchedule'] = $schedule
    }

    $collection = New-CMDeviceCollection @params
    Write-Log "Created collection '$Name' (ID: $($collection.CollectionID))"
    return $collection
}

function Copy-ManagedCollection {
    <#
    .SYNOPSIS
        Clones an existing collection and returns the clone.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$SourceCollectionId,
        [Parameter(Mandatory)][string]$NewName
    )

    if (-not $PSCmdlet.ShouldProcess($SourceCollectionId, "Clone collection as '$NewName'")) { return }
    Write-Log "Cloning collection $SourceCollectionId as '$NewName'..."

    [void](Copy-CMCollection -Id $SourceCollectionId -NewName $NewName -PassThru -ErrorAction Stop)
    # Copy-CMCollection -PassThru returns the source collection on the lab site (checked on
    # CM01), not the clone. Read the clone back by its exact name.
    $clone = @(Get-CMDeviceCollection -Name $NewName -ErrorAction Stop | Where-Object { [string]$_.Name -ceq $NewName }) | Select-Object -First 1
    if (-not $clone) { throw "Configuration Manager did not return the cloned collection '$NewName'." }
    Write-Log "Cloned to '$NewName' (ID: $($clone.CollectionID))"
    return $clone
}

function Remove-ManagedCollection {
    <#
    .SYNOPSIS
        Deletes a device collection with safety check.
    .DESCRIPTION
        Blocks deletion of built-in collections (IDs starting with SMS). The
        check ignores leading and trailing white space and letter case.
        Returns $true when it deleted the collection, $false when it blocked
        the deletion or ran under -WhatIf.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId
    )

    $CollectionId = $CollectionId.Trim()
    if ($CollectionId -like 'SMS*') {
        Write-Log "BLOCKED: Cannot delete built-in collection $CollectionId" -Level WARN
        return $false
    }

    if (-not $PSCmdlet.ShouldProcess($CollectionId, 'Remove device collection')) { return $false }
    Write-Log "Removing collection $CollectionId..."

    Remove-CMDeviceCollection -CollectionId $CollectionId -Force -ErrorAction Stop
    Write-Log "Removed collection $CollectionId"
    return $true
}

function Set-CollectionProperties {
    <#
    .SYNOPSIS
        Updates collection name, comment, or refresh type.
    .DESCRIPTION
        RefreshType is 1 (Manual), 2 (Periodic), 4 (Continuous) or 6 (Both).
        Any other value throws before the site is called. An empty Comment
        clears the comment; leaving Comment out keeps it. Refresh type 2 or 6 sends a
        7-day schedule when the collection is not periodic yet. A collection that is
        already periodic (2 or 6) keeps its schedule.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [string]$NewName,
        [string]$Comment,
        [int]$RefreshType
    )

    $params = @{
        CollectionId = $CollectionId
        ErrorAction  = 'Stop'
    }
    if ($NewName)     { $params['NewName'] = $NewName }
    if ($PSBoundParameters.ContainsKey('Comment')) { $params['Comment'] = $Comment }
    if ($PSBoundParameters.ContainsKey('RefreshType')) {
        if ($RefreshType -notin 1, 2, 4, 6) { throw "Invalid refresh type $RefreshType. Use 1 (Manual), 2 (Periodic), 4 (Continuous) or 6 (Both)." }
        $params['RefreshType'] = $RefreshType
        # Periodic (2) and Both (6) need a refresh schedule, as in New-ManagedCollection. A collection
        # that is already periodic keeps its own schedule (for example when 2 changes to 6).
        if ($RefreshType -in 2, 6) {
            $current = Get-CMDeviceCollection -Id $CollectionId -ErrorAction Stop | Select-Object -First 1
            if ([int]$current.RefreshType -notin 2, 6) { $params['RefreshSchedule'] = New-CMSchedule -RecurInterval Days -RecurCount 7 }
        }
    }

    if (-not $PSCmdlet.ShouldProcess($CollectionId, 'Update collection properties')) { return }
    Write-Log "Updating properties for collection $CollectionId..."
    Set-CMCollection @params
    Write-Log "Updated collection $CollectionId"
}

# ---------------------------------------------------------------------------
# Membership Management
# ---------------------------------------------------------------------------

function Add-DirectMember {
    <#
    .SYNOPSIS
        Adds a device to a collection by name (resolves ResourceId automatically).
    .DESCRIPTION
        The name matches one device exactly (ignoring letter case). A wildcard
        such as * is plain text. Returns $false, and adds nothing, when no
        device or more than one device has that name, and under -WhatIf.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$DeviceName
    )

    Write-Log "Resolving ResourceId for '$DeviceName'..."

    try {
        $devices = @(Get-CMDevice -Name $DeviceName -DisableWildcardHandling -ErrorAction Stop |
                Where-Object { [string]$_.Name -ieq $DeviceName })
    }
    catch {
        Write-Log "Device lookup for '$DeviceName' failed: $($_.Exception.Message)" -Level ERROR
        return $false
    }
    if ($devices.Count -eq 0) {
        Write-Log "Device '$DeviceName' not found in Configuration Manager" -Level ERROR
        return $false
    }
    if ($devices.Count -gt 1) {
        Write-Log "More than one device is named '$DeviceName' ($($devices.Count) records); nothing was added" -Level ERROR
        return $false
    }

    $resourceId = $devices[0].ResourceID
    if (-not $PSCmdlet.ShouldProcess("$DeviceName (ResourceId $resourceId)", "Add to collection $CollectionId")) { return $false }
    Write-Log "Adding '$DeviceName' (ResourceId: $resourceId) to collection $CollectionId..."

    Add-CMDeviceCollectionDirectMembershipRule -CollectionId $CollectionId -ResourceId $resourceId -ErrorAction Stop
    Write-Log "Added '$DeviceName' to collection $CollectionId"
    return $true
}

function Remove-DirectMember {
    <#
    .SYNOPSIS
        Removes a direct member from a collection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][int]$ResourceId
    )

    if (-not $PSCmdlet.ShouldProcess("ResourceId $ResourceId", "Remove from collection $CollectionId")) { return }
    Write-Log "Removing ResourceId $ResourceId from collection $CollectionId..."

    Remove-CMDeviceCollectionDirectMembershipRule -CollectionId $CollectionId -ResourceId $ResourceId -Force -ErrorAction Stop
    Write-Log "Removed ResourceId $ResourceId from collection $CollectionId"
}

function Add-QueryRule {
    <#
    .SYNOPSIS
        Adds a WQL query membership rule to a collection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$RuleName,
        [Parameter(Mandatory)][string]$QueryExpression
    )

    if (-not $PSCmdlet.ShouldProcess($CollectionId, "Add query rule '$RuleName'")) { return }
    Write-Log "Adding query rule '$RuleName' to collection $CollectionId..."

    Add-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $RuleName -QueryExpression $QueryExpression -ErrorAction Stop
    Write-Log "Added query rule '$RuleName'"
}

function Remove-QueryRule {
    <#
    .SYNOPSIS
        Removes a query membership rule from a collection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$RuleName
    )

    if (-not $PSCmdlet.ShouldProcess($CollectionId, "Remove query rule '$RuleName'")) { return }
    Write-Log "Removing query rule '$RuleName' from collection $CollectionId..."

    Remove-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $RuleName -Force -ErrorAction Stop
    Write-Log "Removed query rule '$RuleName'"
}

function Update-QueryRule {
    <#
    .SYNOPSIS
        Updates a query rule by removing the old one and adding a new one.
    .DESCRIPTION
        There is no native update cmdlet for query rules. This reads the old
        rule, removes it, and adds the replacement. When the site refuses the
        replacement, the old rule is added back and the error is thrown with a
        note on whether the old rule was restored. When the old rule does not
        exist, nothing changes and the function throws.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$OldRuleName,
        [Parameter(Mandatory)][string]$NewRuleName,
        [Parameter(Mandatory)][string]$NewQueryExpression
    )

    $old = @(Get-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $OldRuleName -ErrorAction Stop |
            Where-Object { [string]$_.RuleName -ieq $OldRuleName }) | Select-Object -First 1
    if (-not $old) { throw "Query rule '$OldRuleName' not found on collection $CollectionId." }

    if (-not $PSCmdlet.ShouldProcess($CollectionId, "Replace query rule '$OldRuleName' with '$NewRuleName'")) { return }
    Write-Log "Updating query rule '$OldRuleName' on collection $CollectionId..."

    Remove-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $OldRuleName -Force -ErrorAction Stop
    try {
        Add-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $NewRuleName -QueryExpression $NewQueryExpression -ErrorAction Stop
    }
    catch {
        $reason = $_.Exception.Message
        $restored = $false
        try {
            Add-CMDeviceCollectionQueryMembershipRule -CollectionId $CollectionId -RuleName $OldRuleName -QueryExpression ([string]$old.QueryExpression) -ErrorAction Stop
            $restored = $true
        } catch { Write-Log "Could not restore query rule '$OldRuleName': $($_.Exception.Message)" -Level ERROR }
        if ($restored) { throw "$reason (the old rule '$OldRuleName' was restored)" }
        throw "$reason (the old rule '$OldRuleName' was removed and not restored)"
    }

    Write-Log "Updated query rule '$OldRuleName' -> '$NewRuleName'"
}

function Add-IncludeRule {
    <#
    .SYNOPSIS
        Adds an include collection membership rule.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$IncludeCollectionId
    )

    if (-not $PSCmdlet.ShouldProcess($CollectionId, "Include collection $IncludeCollectionId")) { return }
    Write-Log "Adding include rule for $IncludeCollectionId to collection $CollectionId..."

    Add-CMDeviceCollectionIncludeMembershipRule -CollectionId $CollectionId -IncludeCollectionId $IncludeCollectionId -ErrorAction Stop
    Write-Log "Added include rule"
}

function Add-ExcludeRule {
    <#
    .SYNOPSIS
        Adds an exclude collection membership rule.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId,
        [Parameter(Mandatory)][string]$ExcludeCollectionId
    )

    if (-not $PSCmdlet.ShouldProcess($CollectionId, "Exclude collection $ExcludeCollectionId")) { return }
    Write-Log "Adding exclude rule for $ExcludeCollectionId to collection $CollectionId..."

    Add-CMDeviceCollectionExcludeMembershipRule -CollectionId $CollectionId -ExcludeCollectionId $ExcludeCollectionId -ErrorAction Stop
    Write-Log "Added exclude rule"
}

function Invoke-CollectionEvaluation {
    <#
    .SYNOPSIS
        Forces immediate membership evaluation for a collection.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$CollectionId
    )

    if (-not $PSCmdlet.ShouldProcess($CollectionId, 'Evaluate collection membership')) { return }
    Write-Log "Forcing evaluation for collection $CollectionId..."

    Invoke-CMCollectionUpdate -CollectionId $CollectionId -ErrorAction Stop
    Write-Log "Evaluation triggered for $CollectionId"
}

# ---------------------------------------------------------------------------
# WQL Validation & Preview
# ---------------------------------------------------------------------------

function Test-WqlQuery {
    <#
    .SYNOPSIS
        Validates a WQL query expression with Invoke-CMWmiQuery.
    .DESCRIPTION
        Returns a PSCustomObject with IsValid, ResultCount, and ErrorMessage.
    #>
    param(
        [Parameter(Mandatory)][string]$QueryExpression
    )

    Write-Log "Validating WQL query..."

    try {
        $results = @(Invoke-CMWmiQuery -Query $QueryExpression -Option Lazy -ErrorAction Stop)
        Write-Log "Query valid, $($results.Count) results"
        return [PSCustomObject]@{
            IsValid      = $true
            ResultCount  = $results.Count
            ErrorMessage = ''
        }
    }
    catch {
        Write-Log "Query validation failed: $_" -Level WARN
        return [PSCustomObject]@{
            IsValid      = $false
            ResultCount  = 0
            ErrorMessage = 'The query is not valid. See the log file.'
        }
    }
}

function ConvertTo-WqlPreviewRows {
    <#
    .SYNOPSIS
        Turns the objects that Invoke-CMWmiQuery returns into columns and rows for the preview grid.
    .DESCRIPTION
        A query on one class names its columns in PropertyNames. A query that joins classes returns one
        item per class, and the columns are named Class.Property. Name and ResourceId come first, then the
        other columns in alphabetical order. At most $MaxColumns columns are kept, so that a select * query
        stays readable. A value that is a list becomes one text with commas. The rows are plain objects
        with one text value per column.
    #>
    param(
        [AllowNull()][object[]]$Results,
        [int]$MaxColumns = 12
    )

    $items = @($Results | Where-Object { $null -ne $_ })
    $columns = [System.Collections.Generic.List[string]]::new()
    $getValue = {
        param($Object, $Name)
        $v = $null
        try { $v = $Object.$Name } catch { $v = $null }
        if ($null -eq $v) { return '' }
        if ($v -is [datetime]) { return $v.ToString('yyyy-MM-dd HH:mm:ss') }
        if ($v -is [System.Array]) { return (@($v | ForEach-Object { [string]$_ }) -join ', ') }
        return [string]$v
    }
    # One pass over the first object decides the columns: a plain class or a join of classes.
    $first = if ($items.Count -gt 0) { $items[0] } else { $null }
    $plain = @()
    if ($first -and $first.PSObject.Properties['PropertyNames'] -and $first.PropertyNames) { $plain = @($first.PropertyNames | ForEach-Object { [string]$_ }) }
    $joined = [System.Collections.Generic.List[object]]::new()
    if ($first -and $plain.Count -eq 0) {
        foreach ($p in $first.PSObject.Properties) {
            $inner = $null
            try { $inner = @($p.Value)[0] } catch { $inner = $null }
            if ($p.Name -like 'SMS_*' -and $inner -and $inner.PSObject.Properties['PropertyNames'] -and $inner.PropertyNames) {
                foreach ($n in @($inner.PropertyNames)) { [void]$joined.Add([pscustomobject]@{ Column = ('{0}.{1}' -f $p.Name, $n); Class = $p.Name; Property = [string]$n }) }
            }
        }
    }
    if ($first -and $plain.Count -eq 0 -and $joined.Count -eq 0) {
        # An object without a PropertyNames list: its own properties, without the provider plumbing.
        $skip = 'SmsProviderObjectPath', 'ManagedObject', 'EmbeddedProperties', 'EmbeddedPropertyLists', 'OverridingObjectClass', 'RegMultiStringLists', 'SecurityVerbs'
        $plain = @($first.PSObject.Properties | Where-Object { $_.Name -notin $skip -and $_.Name -notlike 'PS*' } | ForEach-Object { $_.Name })
    }
    if ($plain.Count -gt 0) {
        $head = @($plain | Where-Object { $_ -in 'Name', 'ResourceId', 'ResourceID' } | Sort-Object { if ($_ -eq 'Name') { 0 } else { 1 } })
        $rest = @($plain | Where-Object { $_ -notin $head } | Sort-Object)
        foreach ($c in (@($head) + @($rest))) { if ($columns.Count -lt $MaxColumns) { [void]$columns.Add($c) } }
    }
    else {
        $head = @($joined | Where-Object { $_.Property -in 'Name', 'ResourceId', 'ResourceID' })
        $rest = @($joined | Where-Object { $_.Property -notin 'Name', 'ResourceId', 'ResourceID' })
        foreach ($c in (@($head) + @($rest))) { if ($columns.Count -lt $MaxColumns) { [void]$columns.Add($c.Column) } }
    }
    $rows = foreach ($r in $items) {
        $row = [ordered]@{}
        foreach ($c in $columns) {
            if ($plain.Count -gt 0) { $row[$c] = & $getValue $r $c }
            else {
                $meta = $joined | Where-Object { $_.Column -eq $c } | Select-Object -First 1
                $inner = $null
                try { $inner = @($r.($meta.Class))[0] } catch { $inner = $null }
                $row[$c] = if ($inner) { & $getValue $inner $meta.Property } else { '' }
            }
        }
        [pscustomobject]$row
    }
    return [pscustomobject]@{ Columns = @($columns); Rows = @($rows) }
}

function Invoke-WqlPreview {
    <#
    .SYNOPSIS
        Runs a WQL query and returns the first rows for the preview grid.
    .DESCRIPTION
        Returns IsValid, ErrorMessage, TotalCount (all rows the query returned), Columns and Rows (at most MaxResults).
        Results holds the same rows. A query that fails sets IsValid to false and ErrorMessage to a short text (the details go to the log) and returns no rows; the caller
        shows the message, never a count of zero.
    #>
    param(
        [Parameter(Mandatory)][string]$QueryExpression,
        [int]$MaxResults = 200
    )

    Write-Log "Running WQL preview (max $MaxResults rows)..."

    try {
        $results = @(Invoke-CMWmiQuery -Query $QueryExpression -ErrorAction Stop)
        $shown = if ($results.Count -gt $MaxResults) { @($results | Select-Object -First $MaxResults) } else { $results }
        $table = ConvertTo-WqlPreviewRows -Results $shown

        Write-Log "Preview returned $(@($table.Rows).Count) of $($results.Count) total rows"
        return [PSCustomObject]@{
            IsValid      = $true
            ErrorMessage = ''
            TotalCount   = $results.Count
            Columns      = @($table.Columns)
            Rows         = @($table.Rows)
            Results      = @($table.Rows)
        }
    }
    catch {
        Write-Log "WQL preview failed: $_" -Level ERROR
        return [PSCustomObject]@{
            IsValid      = $false
            ErrorMessage = 'The preview failed. See the log file.'
            TotalCount   = 0
            Columns      = @()
            Rows         = @()
            Results      = @()
        }
    }
}

# ---------------------------------------------------------------------------
# Templates
# ---------------------------------------------------------------------------

function Get-OperationalTemplates {
    <#
    .SYNOPSIS
        Loads the operational collection templates from JSON.
    #>
    param(
        [string]$TemplatesPath
    )

    if (-not $TemplatesPath) {
        $TemplatesPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Templates\operational-collections.json'
    }

    if (-not (Test-Path -LiteralPath $TemplatesPath)) {
        Write-Log "Operational templates not found: $TemplatesPath" -Level WARN
        return @()
    }

    try {
        # Read as UTF-8 and unroll the array in a second step: Windows PowerShell 5.1 decodes a
        # file without a byte order mark as ANSI and returns a JSON array as one object.
        $parsed = Get-Content -LiteralPath $TemplatesPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $templates = @(@($parsed) | Where-Object { $null -ne $_ })
        Write-Log "Loaded $(@($templates).Count) operational templates"
        return $templates
    }
    catch {
        Write-Log "Failed to load operational templates: $_" -Level ERROR
        return @()
    }
}

function Get-ParameterizedTemplates {
    <#
    .SYNOPSIS
        Loads the parameterized WQL templates from JSON.
    #>
    param(
        [string]$TemplatesPath
    )

    if (-not $TemplatesPath) {
        $TemplatesPath = Join-Path (Split-Path $PSScriptRoot -Parent) 'Templates\parameterized-templates.json'
    }

    if (-not (Test-Path -LiteralPath $TemplatesPath)) {
        Write-Log "Parameterized templates not found: $TemplatesPath" -Level WARN
        return @()
    }

    try {
        # Read as UTF-8 and unroll the array in a second step: Windows PowerShell 5.1 decodes a
        # file without a byte order mark as ANSI and returns a JSON array as one object.
        $parsed = Get-Content -LiteralPath $TemplatesPath -Raw -Encoding UTF8 | ConvertFrom-Json
        $templates = @(@($parsed) | Where-Object { $null -ne $_ })
        Write-Log "Loaded $(@($templates).Count) parameterized templates"
        return $templates
    }
    catch {
        Write-Log "Failed to load parameterized templates: $_" -Level ERROR
        return @()
    }
}

function Expand-TemplateParameters {
    <#
    .SYNOPSIS
        Substitutes placeholder values in a template query string.
    .DESCRIPTION
        Takes a query string with {Placeholder} tokens and a hashtable of
        Placeholder -> Value mappings. Returns the expanded query.
    #>
    param(
        [Parameter(Mandatory)][string]$QueryTemplate,
        [Parameter(Mandatory)][hashtable]$ParameterValues
    )

    # One pass over the template: a value that contains another token is not expanded again,
    # so a parameter value cannot pull in another parameter. The longest key wins at a position.
    if ($ParameterValues.Count -eq 0) { return $QueryTemplate }
    $keys = @($ParameterValues.Keys | Where-Object { $_ } | Sort-Object { $_.Length } -Descending | ForEach-Object { [regex]::Escape([string]$_) })
    if ($keys.Count -eq 0) { return $QueryTemplate }
    $pattern = $keys -join '|'
    $expanded = [regex]::Replace($QueryTemplate, $pattern, {
            param($m)
            $v = $ParameterValues[$m.Value]
            if ($null -eq $v) { '' } else { [string]$v }
        })
    return $expanded
}

# ---------------------------------------------------------------------------
# Export
# ---------------------------------------------------------------------------

function Export-CollectionCsv {
    <#
    .SYNOPSIS
        Exports object rows (for example a grid's ItemsSource) to CSV.
    .DESCRIPTION
        Accepts the row objects directly. When -Column is supplied, only those properties are
        written, in that order; otherwise every property of the rows is written.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Row,
        [Parameter(Mandatory)][string]$OutputPath,
        [string[]]$Column
    )

    $parentDir = Split-Path -Path $OutputPath -Parent
    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $out = if ($Column) { $Row | Select-Object -Property $Column } else { $Row }
    $out | Export-Csv -LiteralPath $OutputPath -NoTypeInformation -Encoding UTF8
    Write-Log "Exported CSV to $OutputPath"
}

function Export-CollectionHtml {
    <#
    .SYNOPSIS
        Exports object rows to a self-contained HTML report.
    .DESCRIPTION
        Accepts the row objects directly. -Column selects/orders the columns (defaults to the
        first row's properties). All header and cell values are HTML-encoded so names or comments
        containing < > & " can't corrupt the report.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Row,
        [Parameter(Mandatory)][string]$OutputPath,
        [string[]]$Column,
        [string]$ReportTitle = 'Collection and Compliance Manager Report'
    )

    $parentDir = Split-Path -Path $OutputPath -Parent
    if ($parentDir -and -not (Test-Path -LiteralPath $parentDir)) {
        New-Item -ItemType Directory -Path $parentDir -Force | Out-Null
    }

    $cols = if ($Column) { $Column }
            elseif (@($Row).Count) { @($Row[0].PSObject.Properties.Name) }
            else { @() }

    $css = @(
        '<style>',
        'body { font-family: "Segoe UI", Arial, sans-serif; margin: 20px; background: #fafafa; }',
        'h1 { color: #0078D4; margin-bottom: 4px; }',
        '.summary { color: #666; margin-bottom: 12px; font-size: 0.9em; }',
        'table { border-collapse: collapse; width: 100%; margin-top: 12px; }',
        'th { background: #0078D4; color: #fff; padding: 8px 12px; text-align: left; }',
        'td { padding: 6px 12px; border-bottom: 1px solid #e0e0e0; }',
        'tr:nth-child(even) { background: #f5f5f5; }',
        '</style>'
    ) -join "`r`n"

    $headerRow = ($cols | ForEach-Object { '<th>' + [System.Net.WebUtility]::HtmlEncode([string]$_) + '</th>' }) -join ''
    $bodyRows = foreach ($r in $Row) {
        $cells = foreach ($c in $cols) {
            '<td>' + [System.Net.WebUtility]::HtmlEncode([string]$r.$c) + '</td>'
        }
        "<tr>$($cells -join '')</tr>"
    }

    $titleEnc = [System.Net.WebUtility]::HtmlEncode($ReportTitle)
    $html = @(
        '<!DOCTYPE html>',
        '<html><head><meta charset="utf-8"><title>' + $titleEnc + '</title>',
        $css,
        '</head><body>',
        "<h1>$titleEnc</h1>",
        "<div class='summary'>Generated: $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') | Rows: $(@($Row).Count)</div>",
        "<table><thead><tr>$headerRow</tr></thead>",
        "<tbody>$($bodyRows -join "`r`n")</tbody></table>",
        '</body></html>'
    ) -join "`r`n"

    Set-Content -LiteralPath $OutputPath -Value $html -Encoding UTF8
    Write-Log "Exported HTML to $OutputPath"
}

# ---------------------------------------------------------------------------
# Catalog (CI-CB)
# ---------------------------------------------------------------------------

function Test-CatalogMetadata {
    <#
    .SYNOPSIS
        Validates a parsed catalog entry's metadata against the CI-CB schema.
    .DESCRIPTION
        Checks the metadata.psd1 hashtable for the required keys, their types, and
        the nested structure described in docs/CATALOG-SCHEMA.md. Returns an object
        with IsValid (bool) and Errors (string[], empty when valid). Pass
        -ExpectedSubcategory (the parent folder name) to enforce the rule that
        Subcategory must equal the parent folder name.

        Lifecycle/enum fields (Mechanism, Status, Severity) are only required to be
        non-empty strings -- the schema permits values beyond those used today, so
        this does not hard-fail on unknown ones.
    #>
    param(
        [Parameter(Mandatory)][hashtable]$Metadata,
        [string]$ExpectedSubcategory
    )

    $errors = [System.Collections.Generic.List[string]]::new()

    # Required top-level keys, in schema order.
    $requiredKeys = @(
        'Id', 'Version', 'DisplayName', 'Subcategory', 'Mechanism', 'Status',
        'Description', 'Severity', 'Cves', 'TenablePlugins', 'KbReferences',
        'OsScope', 'RebootRequired', 'RegistrySurface', 'Builder', 'DependsOn',
        'Produces'
    )
    foreach ($key in $requiredKeys) {
        if (-not $Metadata.ContainsKey($key)) { $errors.Add("Missing required key: $key") }
    }

    # Helpers close over $Metadata/$errors; calling .Add() mutates the shared list.
    $reqString = {
        param($name)
        if (-not $Metadata.ContainsKey($name)) { return }
        if (($Metadata[$name] -isnot [string]) -or [string]::IsNullOrWhiteSpace($Metadata[$name])) {
            $errors.Add("$name must be a non-empty string")
        }
    }
    $reqStringArray = {
        param($name)
        if (-not $Metadata.ContainsKey($name)) { return }
        $val = $Metadata[$name]
        if ($val -isnot [array]) { $errors.Add("$name must be an array (string[])"); return }
        foreach ($el in $val) { if ($el -isnot [string]) { $errors.Add("$name must contain only strings"); return } }
    }
    $reqIntArray = {
        param($name)
        if (-not $Metadata.ContainsKey($name)) { return }
        $val = $Metadata[$name]
        if ($val -isnot [array]) { $errors.Add("$name must be an array (int[])"); return }
        foreach ($el in $val) { if ($el -isnot [int]) { $errors.Add("$name must contain only integers"); return } }
    }

    & $reqString 'Id'
    & $reqString 'Version'
    & $reqString 'DisplayName'
    & $reqString 'Subcategory'
    & $reqString 'Mechanism'
    & $reqString 'Status'
    & $reqString 'Description'
    & $reqString 'Severity'
    & $reqStringArray 'Cves'
    & $reqStringArray 'KbReferences'
    & $reqIntArray 'TenablePlugins'

    if ($Metadata.ContainsKey('Id') -and $Metadata['Id'] -is [string] -and
        $Metadata['Id'] -cnotmatch '^[a-z0-9]+(-[a-z0-9]+)*$') {
        $errors.Add("Id must be kebab-case (lowercase letters, digits, hyphens): '$($Metadata['Id'])'")
    }
    if ($Metadata.ContainsKey('Version') -and $Metadata['Version'] -is [string] -and
        $Metadata['Version'] -notmatch '^\d+\.\d+\.\d+(\.\d+)?$') {
        $errors.Add("Version must be semver, for example 1.0.0: '$($Metadata['Version'])'")
    }
    if ($ExpectedSubcategory -and $Metadata.ContainsKey('Subcategory') -and
        $Metadata['Subcategory'] -ne $ExpectedSubcategory) {
        $errors.Add("Subcategory '$($Metadata['Subcategory'])' must equal parent folder name '$ExpectedSubcategory'")
    }
    if ($Metadata.ContainsKey('RebootRequired') -and $Metadata['RebootRequired'] -isnot [bool]) {
        $errors.Add('RebootRequired must be a boolean')
    }

    # OsScope = @{ Client = string[]; Server = string[] }
    if ($Metadata.ContainsKey('OsScope')) {
        $os = $Metadata['OsScope']
        if ($os -isnot [hashtable]) { $errors.Add('OsScope must be a hashtable') }
        else {
            foreach ($sk in 'Client', 'Server') {
                if (-not $os.ContainsKey($sk)) { $errors.Add("OsScope.$sk is required") }
                elseif ($os[$sk] -isnot [array]) { $errors.Add("OsScope.$sk must be an array (string[])") }
                else { foreach ($el in $os[$sk]) { if ($el -isnot [string]) { $errors.Add("OsScope.$sk must contain only strings"); break } } }
            }
        }
    }

    # RegistrySurface = @( @{ Hive; KeyPath; Values = string[] }, ... )
    if ($Metadata.ContainsKey('RegistrySurface')) {
        $rs = $Metadata['RegistrySurface']
        if ($rs -isnot [array]) { $errors.Add('RegistrySurface must be an array') }
        else {
            for ($i = 0; $i -lt $rs.Count; $i++) {
                $item = $rs[$i]
                if ($item -isnot [hashtable]) { $errors.Add("RegistrySurface[$i] must be a hashtable"); continue }
                if (($item.Hive -isnot [string]) -or [string]::IsNullOrWhiteSpace($item.Hive)) { $errors.Add("RegistrySurface[$i].Hive must be a non-empty string") }
                if (($item.KeyPath -isnot [string]) -or [string]::IsNullOrWhiteSpace($item.KeyPath)) { $errors.Add("RegistrySurface[$i].KeyPath must be a non-empty string") }
                if ($item.Values -isnot [array]) { $errors.Add("RegistrySurface[$i].Values must be an array (string[])") }
                else { foreach ($v in $item.Values) { if ($v -isnot [string]) { $errors.Add("RegistrySurface[$i].Values must contain only strings"); break } } }
            }
        }
    }

    # Builder = @{ ScriptPath; Parameters = @( @{ Name; Type; Required; Default; Description }, ... ) }
    if ($Metadata.ContainsKey('Builder')) {
        $b = $Metadata['Builder']
        if ($b -isnot [hashtable]) { $errors.Add('Builder must be a hashtable') }
        else {
            if (($b.ScriptPath -isnot [string]) -or [string]::IsNullOrWhiteSpace($b.ScriptPath)) { $errors.Add('Builder.ScriptPath must be a non-empty string') }
            elseif ((Test-CcmRootedPath -Path $b.ScriptPath) -or ($b.ScriptPath -match '(^|[\\/])\.\.([\\/]|$)')) {
                $errors.Add('Builder.ScriptPath must be a relative path inside the entry folder')
            }
            if ($b.Parameters -isnot [array]) { $errors.Add('Builder.Parameters must be an array') }
            else {
                $validTypes = @('String', 'Switch', 'Int', 'StringArray')
                for ($i = 0; $i -lt $b.Parameters.Count; $i++) {
                    $p = $b.Parameters[$i]
                    if ($p -isnot [hashtable]) { $errors.Add("Builder.Parameters[$i] must be a hashtable"); continue }
                    if (($p.Name -isnot [string]) -or [string]::IsNullOrWhiteSpace($p.Name)) { $errors.Add("Builder.Parameters[$i].Name must be a non-empty string") }
                    if (($p.Type -isnot [string]) -or ($p.Type -notin $validTypes)) { $errors.Add("Builder.Parameters[$i].Type must be one of: $($validTypes -join ', ')") }
                    if ($p.Required -isnot [bool]) { $errors.Add("Builder.Parameters[$i].Required must be a boolean") }
                    if (-not $p.ContainsKey('Default')) { $errors.Add("Builder.Parameters[$i].Default key is required (may be `$null)") }
                    if ($p.Description -isnot [string]) { $errors.Add("Builder.Parameters[$i].Description must be a string") }
                }
            }
        }
    }

    # DependsOn = @( @{ Type; Name; CreatedBy }, ... ) -- may be empty.
    if ($Metadata.ContainsKey('DependsOn')) {
        $dep = $Metadata['DependsOn']
        if ($dep -isnot [array]) { $errors.Add('DependsOn must be an array') }
        else {
            for ($i = 0; $i -lt $dep.Count; $i++) {
                $d = $dep[$i]
                if ($d -isnot [hashtable]) { $errors.Add("DependsOn[$i] must be a hashtable"); continue }
                if (($d.Type -isnot [string]) -or [string]::IsNullOrWhiteSpace($d.Type)) { $errors.Add("DependsOn[$i].Type must be a non-empty string") }
                if (($d.Name -isnot [string]) -or [string]::IsNullOrWhiteSpace($d.Name)) { $errors.Add("DependsOn[$i].Name must be a non-empty string") }
                if (-not $d.ContainsKey('CreatedBy')) { $errors.Add("DependsOn[$i].CreatedBy key is required (may be `$null)") }
                elseif ($null -ne $d.CreatedBy -and (($d.CreatedBy -isnot [string]) -or (Test-CcmRootedPath -Path ([string]$d.CreatedBy)))) {
                    $errors.Add("DependsOn[$i].CreatedBy must be a relative path")
                }
            }
        }
    }

    # Produces = @{ ConfigurationItems = string[]; ConfigurationBaselines = string[] } -- each may be >1.
    if ($Metadata.ContainsKey('Produces')) {
        $pr = $Metadata['Produces']
        if ($pr -isnot [hashtable]) { $errors.Add('Produces must be a hashtable') }
        else {
            foreach ($pk in 'ConfigurationItems', 'ConfigurationBaselines') {
                if (-not $pr.ContainsKey($pk)) { $errors.Add("Produces.$pk is required") }
                elseif ($pr[$pk] -isnot [array]) { $errors.Add("Produces.$pk must be an array (string[])") }
                elseif ($pr[$pk].Count -lt 1) { $errors.Add("Produces.$pk must list at least one artifact") }
                else { foreach ($el in $pr[$pk]) { if ($el -isnot [string]) { $errors.Add("Produces.$pk must contain only strings"); break } } }
            }
        }
    }

    return [pscustomobject]@{
        IsValid = ($errors.Count -eq 0)
        Errors  = [string[]]$errors
    }
}

function Get-CatalogIndex {
    <#
    .SYNOPSIS
        Enumerates a CI-CB catalog clone and returns one typed object per entry.
    .DESCRIPTION
        Walks <CatalogPath>/<Subcategory>/<Entry>/metadata.psd1, parses each with
        Import-PowerShellDataFile (data-only -- no script in the file executes),
        validates it with Test-CatalogMetadata, and returns a PSCustomObject array
        carrying the grid columns, the full metadata, resolved file paths, and the
        validation result.

        A subfolder without a metadata.psd1 is not a catalog entry and is skipped
        (logged). An entry whose metadata.psd1 fails to parse is still returned with
        IsValid = $false so the Catalog view can surface broken files rather than
        silently drop them.

        BuilderPath is resolved relative to the entry folder and must stay under the folder of
        this tool (-ToolRoot). An entry whose builder path leaves that folder gets no BuilderPath and
        IsValid = $false. The caller is expected to filter to IsValid entries before offering deploy.
    #>
    param(
        [Parameter(Mandatory)][string]$CatalogPath,
        [string]$ToolRoot = $script:CcmToolRoot
    )

    if (-not (Test-Path -LiteralPath $CatalogPath)) {
        throw "Catalog path not found: $CatalogPath"
    }

    $results = [System.Collections.Generic.List[object]]::new()

    $subDirs = Get-ChildItem -LiteralPath $CatalogPath -Directory -ErrorAction Stop
    foreach ($sub in $subDirs) {
        $entryDirs = Get-ChildItem -LiteralPath $sub.FullName -Directory -ErrorAction SilentlyContinue
        foreach ($entry in $entryDirs) {
            $metaPath = Join-Path $entry.FullName 'metadata.psd1'
            if (-not (Test-Path -LiteralPath $metaPath)) {
                Write-Log "Skipping '$($sub.Name)\$($entry.Name)': no metadata.psd1" -Level WARN
                continue
            }

            $metadata = $null
            $parseError = $null
            try {
                $metadata = Import-PowerShellDataFile -LiteralPath $metaPath -ErrorAction Stop
            }
            catch {
                $parseError = $_.Exception.Message
            }

            if ($null -eq $metadata) {
                Write-Log "Failed to parse ${metaPath}: $parseError" -Level ERROR
                $results.Add([pscustomobject]@{
                        Id               = $entry.Name
                        DisplayName      = $entry.Name
                        Subcategory      = $sub.Name
                        Severity         = $null
                        Status           = $null
                        Mechanism        = $null
                        Cves             = @()
                        TenablePlugins   = @()
                        KbReferences     = @()
                        RebootRequired   = $null
                        OsScope          = $null
                        RegistrySurface  = @()
                        Builder          = $null
                        DependsOn        = @()
                        Produces         = $null
                        EntryPath        = $entry.FullName
                        MetadataPath     = $metaPath
                        BuilderPath      = $null
                        Metadata         = $null
                        IsValid          = $false
                        ValidationErrors = @("metadata.psd1 failed to parse: $parseError")
                    })
                continue
            }

            $validation = Test-CatalogMetadata -Metadata $metadata -ExpectedSubcategory $sub.Name
            $entryErrors = @($validation.Errors)
            $entryValid = $validation.IsValid

            $builderPath = $null
            if (($metadata.Builder -is [hashtable]) -and ($metadata.Builder.ScriptPath -is [string]) -and $metadata.Builder.ScriptPath) {
                $resolved = Resolve-CatalogScriptPath -BasePath $entry.FullName -RelativePath $metadata.Builder.ScriptPath -ToolRoot $ToolRoot
                if ($resolved.IsContained) { $builderPath = $resolved.Path }
                else {
                    $entryValid = $false
                    $entryErrors += ('Builder.ScriptPath is refused: {0}' -f $resolved.Reason)
                    Write-Log ("Catalog entry '{0}': builder script refused: {1}" -f $entry.Name, $resolved.Reason) -Level WARN
                }
            }

            $results.Add([pscustomobject]@{
                    Id               = $metadata.Id
                    DisplayName      = $metadata.DisplayName
                    Subcategory      = $metadata.Subcategory
                    Severity         = $metadata.Severity
                    Status           = $metadata.Status
                    Mechanism        = $metadata.Mechanism
                    Cves             = @($metadata.Cves)
                    TenablePlugins   = @($metadata.TenablePlugins)
                    KbReferences     = @($metadata.KbReferences)
                    RebootRequired   = $metadata.RebootRequired
                    OsScope          = $metadata.OsScope
                    RegistrySurface  = @($metadata.RegistrySurface)
                    Builder          = $metadata.Builder
                    DependsOn        = @($metadata.DependsOn)
                    Produces         = $metadata.Produces
                    EntryPath        = $entry.FullName
                    MetadataPath     = $metaPath
                    BuilderPath      = $builderPath
                    Metadata         = $metadata
                    IsValid          = $entryValid
                    ValidationErrors = [string[]]$entryErrors
                })
        }
    }

    $noun = if ($results.Count -eq 1) { 'entry' } else { 'entries' }
    Write-Log "Catalog index: $($results.Count) $noun under $CatalogPath"
    return $results.ToArray()
}

function Get-CatalogEntry {
    <#
    .SYNOPSIS
        Returns a single catalog entry by Id (re-read fresh from disk).
    .DESCRIPTION
        Convenience over Get-CatalogIndex for the deploy flow, which re-reads the
        entry at deploy time rather than trusting a possibly-stale grid row.
        Returns $null if no entry with that Id exists under the catalog.
    #>
    param(
        [Parameter(Mandatory)][string]$CatalogPath,
        [Parameter(Mandatory)][string]$Id,
        [string]$ToolRoot = $script:CcmToolRoot
    )
    return Get-CatalogIndex -CatalogPath $CatalogPath -ToolRoot $ToolRoot | Where-Object { $_.Id -eq $Id } | Select-Object -First 1
}

function Get-CatalogBuilderArgumentList {
    <#
    .SYNOPSIS
        Builds the powershell.exe argument list for a catalog builder from form values.
    .DESCRIPTION
        Maps each Builder.Parameters entry against the supplied Values hashtable
        (Name -> value) and emits arguments per Type:
          String / Int -> -Name value   (only when a non-empty value is present)
          Switch       -> -Name          (only when the value is truthy)
          StringArray  -> -Name a,b,c    (comma-joined; StringArray is unused today)
        Parameter order follows Builder.Parameters. Returns a string[].
    #>
    param(
        [Parameter(Mandatory)]$Entry,
        [hashtable]$Values = @{}
    )
    $argList = @()
    $params = @()
    if ($Entry.Builder -and $Entry.Builder.Parameters) { $params = @($Entry.Builder.Parameters) }
    foreach ($p in $params) {
        $name = [string]$p.Name
        if (-not $name) { continue }
        $val = if ($Values.ContainsKey($name)) { $Values[$name] } else { $null }
        switch ([string]$p.Type) {
            'Switch' {
                $on = ($val -is [bool] -and $val) -or ([string]$val -eq 'True') -or ([string]$val -eq '1')
                if ($on) { $argList += "-$name" }
            }
            'StringArray' {
                $items = if ($val -is [array]) { @($val) } elseif ($val) { @(([string]$val) -split '\s*,\s*') } else { @() }
                $items = @($items | Where-Object { "$_" -ne '' })
                if ($items.Count) { $argList += "-$name"; $argList += ($items -join ',') }
            }
            default {
                if ($null -ne $val -and [string]$val -ne '') { $argList += "-$name"; $argList += [string]$val }
            }
        }
    }
    return , ([string[]]$argList)
}

# ---------------------------------------------------------------------------
# Catalog scripts: where they may be, who vouches for them, how they run
# ---------------------------------------------------------------------------
# A builder or a creator script comes from catalog metadata, and the catalog folder can be a share or a clone. A script runs
# only when it stays under the folder of this tool AND is vouched for: its text matches a pinned SHA-256 value (the list is
# Module\TrustedScripts.psd1, shipped with the tool, never read from the catalog) or it has a valid Authenticode signature.

function Test-CcmRootedPath {
    # True for a rooted path, a drive-relative path, a UNC path, and a text that is not a valid path at all.
    [OutputType([bool])]
    param([string]$Path)
    try { return [IO.Path]::IsPathRooted($Path) } catch { return $true }
}

function Get-CcmScriptHash {
    <#
    .SYNOPSIS
        Returns the SHA-256 of a script file, as upper-case hex, with CRLF counted as LF and without a byte order mark.
    .DESCRIPTION
        The same script has CRLF in a Windows checkout and LF in a release archive. The hash ignores that difference and
        nothing else: every other byte counts.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([Parameter(Mandatory)][string]$Path)
    $bytes = [IO.File]::ReadAllBytes($Path)
    $start = 0
    if ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF) { $start = 3 }
    $kept = New-Object 'System.Collections.Generic.List[byte]' -ArgumentList $bytes.Length
    for ($i = $start; $i -lt $bytes.Length; $i++) {
        if ($bytes[$i] -eq 13 -and ($i + 1) -lt $bytes.Length -and $bytes[$i + 1] -eq 10) { continue }
        $kept.Add($bytes[$i])
    }
    $sha = [Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($sha.ComputeHash($kept.ToArray())) -replace '-', '') } finally { $sha.Dispose() }
}

function Get-CcmPinnedScriptHash {
    <#
    .SYNOPSIS
        Reads the pinned script hashes that ship with the tool (Module\TrustedScripts.psd1). An empty table when there is none.
    #>
    [CmdletBinding()]
    [OutputType([hashtable])]
    param([string]$ToolRoot = $script:CcmToolRoot)
    $file = Join-Path $ToolRoot 'Module\TrustedScripts.psd1'
    if (-not (Test-Path -LiteralPath $file)) { return @{} }
    try {
        $table = Import-PowerShellDataFile -LiteralPath $file -ErrorAction Stop
        if ($table -is [hashtable]) { return $table }
    } catch { Write-Log ('The list of pinned scripts could not be read: {0}' -f $_.Exception.Message) -Level WARN }
    return @{}
}

function Resolve-CatalogScriptPath {
    <#
    .SYNOPSIS
        Resolves a script path from catalog metadata and says whether it stays under the folder of this tool.
    .DESCRIPTION
        A rooted path, a path with an invalid character, a path that leaves -ToolRoot after resolution, and a path through a
        link (a junction or a symbolic link) are not contained. Returns Path (the full path), IsContained and Reason.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$BasePath,
        [Parameter(Mandatory)][AllowEmptyString()][string]$RelativePath,
        [string]$ToolRoot = $script:CcmToolRoot
    )
    $result = [pscustomobject]@{ Path = $null; IsContained = $false; Reason = '' }
    if ([string]::IsNullOrWhiteSpace($RelativePath)) { $result.Reason = 'The script path is empty.'; return $result }
    if (Test-CcmRootedPath -Path $RelativePath) { $result.Reason = 'The script path is not relative.'; return $result }
    try {
        $full = [IO.Path]::GetFullPath((Join-Path $BasePath $RelativePath))
        $root = [IO.Path]::GetFullPath($ToolRoot).TrimEnd('\', '/')
    } catch { $result.Reason = 'The script path is not valid.'; return $result }
    if (-not $full.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) {
        $result.Reason = 'The script is not under the folder of this tool.'
        return $result
    }
    $current = $full
    while ($current.Length -gt $root.Length) {
        if (Test-Path -LiteralPath $current) {
            $attributes = (Get-Item -LiteralPath $current -Force).Attributes
            if ($attributes -band [IO.FileAttributes]::ReparsePoint) { $result.Reason = 'The script path goes through a link.'; return $result }
        }
        $current = Split-Path -Path $current -Parent
    }
    $result.Path = $full
    $result.IsContained = $true
    return $result
}

function Test-CatalogScriptAllowed {
    <#
    .SYNOPSIS
        Says whether a script may run: it exists, it is under the folder of this tool, and a pinned hash or a valid signature vouches for it.
    .DESCRIPTION
        Returns Allowed, Refusal (empty when allowed), Method ('Pinned hash' or 'Signature'), Detail (the signer, or the hash)
        and Path. The check takes the full path of the script and reads the file at the time of the call: call it right before
        the script starts.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$FullPath,
        [string]$ToolRoot = $script:CcmToolRoot,
        [hashtable]$PinnedHash
    )
    $result = [pscustomobject]@{ Allowed = $false; Refusal = ''; Method = ''; Detail = ''; Path = $FullPath }
    if (-not $PSBoundParameters.ContainsKey('PinnedHash')) { $PinnedHash = Get-CcmPinnedScriptHash -ToolRoot $ToolRoot }
    try {
        $root = [IO.Path]::GetFullPath($ToolRoot).TrimEnd('\', '/')
        $full = [IO.Path]::GetFullPath($FullPath)
    } catch { $result.Refusal = 'Refused: the script path is not valid.'; return $result }
    if (-not $full.StartsWith($root + '\', [StringComparison]::OrdinalIgnoreCase)) {
        $result.Refusal = ('Refused: {0} is not under the folder of this tool.' -f $full)
        return $result
    }
    $relative = $full.Substring($root.Length + 1)
    $walk = Resolve-CatalogScriptPath -BasePath $root -RelativePath $relative -ToolRoot $root
    if (-not $walk.IsContained) { $result.Refusal = ('Refused: {0} {1}' -f $full, $walk.Reason); return $result }
    if (-not (Test-Path -LiteralPath $full -PathType Leaf)) { $result.Refusal = ('Refused: the script {0} was not found.' -f $full); return $result }
    $result.Path = $full

    $key = $relative.Replace('\', '/')
    $hash = Get-CcmScriptHash -Path $full
    $pinned = $null
    foreach ($k in @($PinnedHash.Keys)) { if ([string]$k -ieq $key) { $pinned = [string]$PinnedHash[$k] } }
    if ($pinned -and ($pinned -ieq $hash)) {
        $result.Allowed = $true; $result.Method = 'Pinned hash'; $result.Detail = $hash
        return $result
    }
    $signature = $null
    try { $signature = Get-AuthenticodeSignature -LiteralPath $full -ErrorAction Stop } catch { $null = $_ }
    if ($signature -and [string]$signature.Status -eq 'Valid') {
        $signer = if ($signature.SignerCertificate) { [string]$signature.SignerCertificate.Subject } else { 'unknown signer' }
        $result.Allowed = $true; $result.Method = 'Signature'; $result.Detail = $signer
        return $result
    }
    $why = if ($pinned) { 'its text differs from the pinned hash' } else { 'it has no pinned hash' }
    $status = if ($signature) { [string]$signature.Status } else { 'unreadable' }
    $result.Refusal = ('Refused: {0} is not vouched for ({1}, and the signature is {2}).' -f $full, $why, $status)
    return $result
}

function ConvertTo-CcmProcessArgument {
    # One argument for a command line, quoted by the rules of CommandLineToArgvW, so that the child reads it as one value.
    [OutputType([string])]
    param([AllowEmptyString()][string]$Value)
    if ($Value -eq '') { return '""' }
    if ($Value -notmatch '[\s"]') { return $Value }
    $text = [regex]::Replace($Value, '(\\*)"', '$1$1\"')
    $text = [regex]::Replace($text, '(\\+)$', '$1$1')
    return ('"' + $text + '"')
}

function Invoke-CcmScriptFile {
    <#
    .SYNOPSIS
        Runs a script file in a child powershell.exe that cannot wait for input, with a time limit and a cap on the output.
    .DESCRIPTION
        The caller has already checked the script (Test-CatalogScriptAllowed). The child gets -NoProfile -NonInteractive and
        a closed input stream, so a script that asks a question fails and does not wait. -ExecutionPolicy Bypass is used only
        because the shipped scripts are unsigned and are vouched for by a pinned hash. Standard output and standard error are
        read in blocks and cut into lines, in the order they come. At most -MaxLines lines are kept, and a line is cut at 4000
        characters (the rest of the line is dropped as it is read, so a line without an end cannot fill the memory). The child
        is stopped, by the handle of the process that this function started, when -TimeoutSeconds pass or when
        -CancelState.Requested is set. The child process only is stopped: a process that the script started stays. Returns
        ExitCode, Output, Success, TimedOut, Canceled and Truncated.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][string]$ScriptPath,
        [string[]]$ArgumentList = @(),
        [string]$PowerShellPath = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),
        [ValidateRange(1, 86400)][int]$TimeoutSeconds = 1800,
        [ValidateRange(1, 100000)][int]$MaxLines = 2000,
        [hashtable]$CancelState
    )
    $all = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'Bypass', '-File', $ScriptPath) + @($ArgumentList)
    $info = New-Object System.Diagnostics.ProcessStartInfo
    $info.FileName = $PowerShellPath
    $info.Arguments = (@($all | ForEach-Object { ConvertTo-CcmProcessArgument -Value ([string]$_) }) -join ' ')
    $info.UseShellExecute = $false
    $info.CreateNoWindow = $true
    $info.RedirectStandardInput = $true
    $info.RedirectStandardOutput = $true
    $info.RedirectStandardError = $true

    $lines = New-Object 'System.Collections.Generic.List[string]'
    $limit = 4000
    $truncated = $false
    $timedOut = $false
    $canceled = $false
    $process = [System.Diagnostics.Process]::Start($info)
    try {
        $process.StandardInput.Close()
        # One reader state for each stream: the open task, its buffer, the text of the line in progress, and whether the rest of a
        # long line is being dropped.
        $readers = @(
            @{ Reader = $process.StandardOutput; Buffer = (New-Object char[] 4096); Pending = ''; Skip = $false; Open = $true; Task = $null }
            @{ Reader = $process.StandardError;  Buffer = (New-Object char[] 4096); Pending = ''; Skip = $false; Open = $true; Task = $null }
        )
        foreach ($r in $readers) { $r.Task = $r.Reader.ReadAsync($r.Buffer, 0, $r.Buffer.Length) }
        $deadline = [DateTime]::UtcNow.AddSeconds($TimeoutSeconds)
        while ($readers | Where-Object { $_.Open }) {
            $moved = $false
            foreach ($r in $readers) {
                if (-not $r.Open -or -not $r.Task.IsCompleted) { continue }
                $moved = $true
                $count = 0
                try { $count = $r.Task.Result } catch { $count = 0 }
                $done = @()
                if ($count -le 0) {
                    $r.Open = $false
                    if ($r.Pending.Length -gt 0) { $done += $r.Pending; $r.Pending = '' }
                } else {
                    $text = [string]::new($r.Buffer, 0, $count)
                    $pieces = $text.Split("`n")
                    for ($i = 0; $i -lt $pieces.Count; $i++) {
                        $piece = $pieces[$i]
                        if (-not $r.Skip) {
                            $r.Pending += $piece
                            if ($r.Pending.Length -gt $limit) { $r.Pending = $r.Pending.Substring(0, $limit); $r.Skip = $true }
                        }
                        if ($i -lt $pieces.Count - 1) {
                            $done += $r.Pending
                            $r.Pending = ''
                            $r.Skip = $false
                        }
                    }
                    $r.Task = $r.Reader.ReadAsync($r.Buffer, 0, $r.Buffer.Length)
                }
                foreach ($line in $done) {
                    if ($lines.Count -lt $MaxLines) { $lines.Add($line.TrimEnd("`r")) } else { $truncated = $true }
                }
            }
            if ([DateTime]::UtcNow -ge $deadline) { $timedOut = $true; break }
            if ($CancelState -and $CancelState['Requested']) { $canceled = $true; break }
            if (-not $moved) { Start-Sleep -Milliseconds 25 }
        }
        if (-not $timedOut -and -not $canceled) {
            # Both streams ended. A child that closed them and runs on is still held to the time limit and the cancel flag.
            while (-not $process.WaitForExit(100)) {
                if ([DateTime]::UtcNow -ge $deadline) { $timedOut = $true; break }
                if ($CancelState -and $CancelState['Requested']) { $canceled = $true; break }
            }
        }
        if ($timedOut -or $canceled) {
            try { $process.Kill() } catch { $null = $_ }
            [void]$process.WaitForExit(5000)
        }
        $exit = if ($process.HasExited) { [int]$process.ExitCode } else { -1 }
    } finally {
        $process.Dispose()
    }
    if ($timedOut) { $lines.Add(('The script did not end within {0} seconds and was stopped.' -f $TimeoutSeconds)) }
    if ($canceled) { $lines.Add('The script was stopped on request.') }
    if ($truncated) { $lines.Add(('The output was cut after {0} lines.' -f $MaxLines)) }
    return [pscustomobject]@{
        ExitCode  = $exit
        Output    = $lines.ToArray()
        Success   = ($exit -eq 0 -and -not $timedOut -and -not $canceled)
        TimedOut  = $timedOut
        Canceled  = $canceled
        Truncated = $truncated
    }
}

function Invoke-CatalogBuilder {
    <#
    .SYNOPSIS
        Runs a catalog builder in a separate powershell.exe and captures its output.
    .DESCRIPTION
        Checks the builder first (Test-CatalogScriptAllowed): it must stay under the folder of this tool and a pinned hash or
        a valid signature must vouch for it. Then it starts the builder named by the entry's BuilderPath as a child
        powershell.exe (Invoke-CcmScriptFile) with arguments derived from Values, so a builder crash cannot take down the app.
        stderr is merged into stdout. Returns an object with ExitCode, Output (string[]), and Success ($ExitCode -eq 0).
        Blocking by design -- the caller runs it on a background runspace. Under -WhatIf it runs nothing and returns $null.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]$Entry,
        [hashtable]$Values = @{},
        [string]$PowerShellPath = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),
        [string]$ToolRoot = $script:CcmToolRoot,
        [hashtable]$PinnedHash,
        [int]$TimeoutSeconds = 1800,
        [hashtable]$CancelState
    )
    if (-not $Entry.BuilderPath) { throw 'Catalog entry has no BuilderPath.' }
    if (-not (Test-Path -LiteralPath $Entry.BuilderPath)) {
        throw "Builder script not found: $($Entry.BuilderPath)"
    }
    $allowedArgs = @{ FullPath = [string]$Entry.BuilderPath; ToolRoot = $ToolRoot }
    if ($PSBoundParameters.ContainsKey('PinnedHash')) { $allowedArgs.PinnedHash = $PinnedHash }
    $check = Test-CatalogScriptAllowed @allowedArgs
    if (-not $check.Allowed) { throw $check.Refusal }

    $builderArgs = Get-CatalogBuilderArgumentList -Entry $Entry -Values $Values
    if (-not $PSCmdlet.ShouldProcess($check.Path, 'Run catalog builder')) { return $null }
    Write-Log ("Invoke-CatalogBuilder: {0} ({1}) {2}" -f $check.Path, $check.Method, ($builderArgs -join ' '))

    return Invoke-CcmScriptFile -ScriptPath $check.Path -ArgumentList $builderArgs -PowerShellPath $PowerShellPath -TimeoutSeconds $TimeoutSeconds -CancelState $CancelState
}

function Get-CatalogCreatorCheck {
    <#
    .SYNOPSIS
        Resolves and checks the creator script of a dependency: path, containment and trust, without running it.
    .DESCRIPTION
        Returns Allowed, Refusal, Path, Method and Detail (see Test-CatalogScriptAllowed).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]$Dependency,
        [Parameter(Mandatory)][string]$EntryPath,
        [string]$ToolRoot = $script:CcmToolRoot,
        [hashtable]$PinnedHash
    )
    $none = [pscustomobject]@{ Allowed = $false; Refusal = ''; Method = ''; Detail = ''; Path = $null }
    if (-not $Dependency.CreatedBy) { $none.Refusal = 'The dependency has no creator script.'; return $none }
    $resolved = Resolve-CatalogScriptPath -BasePath $EntryPath -RelativePath ([string]$Dependency.CreatedBy) -ToolRoot $ToolRoot
    if (-not $resolved.IsContained) { $none.Refusal = ('Refused: the creator script path of the dependency is not allowed. {0}' -f $resolved.Reason); return $none }
    $allowedArgs = @{ FullPath = $resolved.Path; ToolRoot = $ToolRoot }
    if ($PSBoundParameters.ContainsKey('PinnedHash')) { $allowedArgs.PinnedHash = $PinnedHash }
    return Test-CatalogScriptAllowed @allowedArgs
}

function Invoke-CatalogCreator {
    <#
    .SYNOPSIS
        Runs the creator script of a dependency in a separate powershell.exe, after the same checks as a builder.
    .DESCRIPTION
        Returns ExitCode, Output, Success, TimedOut, Canceled and Truncated (see Invoke-CcmScriptFile). Throws the refusal text
        when the script is not allowed. Under -WhatIf it runs nothing and returns $null.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)]$Dependency,
        [Parameter(Mandatory)][string]$EntryPath,
        [Parameter(Mandatory)][string]$SiteCode,
        [Parameter(Mandatory)][string]$SiteServer,
        [string]$PowerShellPath = (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'),
        [string]$ToolRoot = $script:CcmToolRoot,
        [hashtable]$PinnedHash,
        [int]$TimeoutSeconds = 1800,
        [hashtable]$CancelState
    )
    $checkArgs = @{ Dependency = $Dependency; EntryPath = $EntryPath; ToolRoot = $ToolRoot }
    if ($PSBoundParameters.ContainsKey('PinnedHash')) { $checkArgs.PinnedHash = $PinnedHash }
    $check = Get-CatalogCreatorCheck @checkArgs
    if (-not $check.Allowed) { throw $check.Refusal }
    if (-not $PSCmdlet.ShouldProcess($check.Path, 'Run creator script')) { return $null }
    Write-Log ("Invoke-CatalogCreator: {0} ({1})" -f $check.Path, $check.Method)
    return Invoke-CcmScriptFile -ScriptPath $check.Path -ArgumentList @('-SiteCode', $SiteCode, '-SiteServer', $SiteServer) -PowerShellPath $PowerShellPath -TimeoutSeconds $TimeoutSeconds -CancelState $CancelState
}

function Test-CatalogDependency {
    <#
    .SYNOPSIS
        Checks whether a catalog entry's dependency exists on the live site.
    .DESCRIPTION
        For a Collection dependency, queries Get-CMDeviceCollection -Name. Resolves the
        optional CreatedBy builder path relative to the entry folder (it may climb out
        of the catalog tree but never out of the folder of this tool) and reports whether that
        creator script is present and allowed. Requires
        an active CM connection for the existence check; returns Exists = $false (and logs)
        if the query cannot run.
    #>
    param(
        [Parameter(Mandatory)]$Dependency,
        [Parameter(Mandatory)][string]$EntryPath,
        [string]$ToolRoot = $script:CcmToolRoot
    )
    $name = [string]$Dependency.Name
    $exists = $false
    try {
        if ([string]$Dependency.Type -eq 'Collection') {
            $exists = [bool](Get-CMDeviceCollection -Name $name)
        } else {
            Write-Log ("Dependency '{0}' has unsupported type '{1}'; cannot verify." -f $name, $Dependency.Type) -Level WARN
        }
    } catch {
        Write-Log ("Dependency check failed for '{0}': {1}" -f $name, $_.Exception.Message) -Level WARN
    }

    $creatorPath = $null
    $creatorRefusal = ''
    if ($Dependency.CreatedBy) {
        $resolved = Resolve-CatalogScriptPath -BasePath $EntryPath -RelativePath ([string]$Dependency.CreatedBy) -ToolRoot $ToolRoot
        if ($resolved.IsContained) { $creatorPath = $resolved.Path } else { $creatorRefusal = $resolved.Reason }
    }

    return [pscustomobject]@{
        Name           = $name
        Type           = [string]$Dependency.Type
        Exists         = $exists
        CreatedBy      = [string]$Dependency.CreatedBy
        CreatorPath    = $creatorPath
        CreatorRefusal = $creatorRefusal
        CanCreate      = [bool]($creatorPath -and (Test-Path -LiteralPath $creatorPath))
    }
}

function Get-CatalogDeployTargetName {
    <#
    .SYNOPSIS
        Returns the names of the collections that a catalog deploy targets: the non-empty values of the parameters whose name has "Collection".
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)][hashtable]$Values)
    # A run that skips the deploy uses no collection.
    if ($Values.ContainsKey('SkipDeploy') -and (($Values['SkipDeploy'] -is [bool] -and $Values['SkipDeploy']) -or [string]$Values['SkipDeploy'] -in 'True', '1')) { return [string[]]@() }
    $names = foreach ($k in $Values.Keys) {
        if ([string]$k -match 'Collection' -and $Values[$k] -isnot [bool] -and -not [string]::IsNullOrWhiteSpace([string]$Values[$k])) { ([string]$Values[$k]).Trim() }
    }
    return [string[]]@($names | Where-Object { $_ } | Select-Object -Unique)
}

function Get-DeployCollectionInfo {
    <#
    .SYNOPSIS
        Looks up one device collection by name on the site and returns its id and member count.
    .DESCRIPTION
        One bulk query of plain columns. Returns Name, Found, Ambiguous (more than one collection has the name), CollectionID,
        MemberCount, IsBuiltIn (the id starts with SMS) and IsAllSystems (SMS00001). A query that fails throws.
    #>
    [CmdletBinding()]
    param([Parameter(Mandatory)][string]$Name)
    $safe = $Name.Replace('\', '\\').Replace("'", "''")
    $rows = @(Invoke-CMWmiQuery -Query ("SELECT CollectionID, Name, MemberCount FROM SMS_Collection WHERE CollectionType = 2 AND Name = '{0}'" -f $safe) -Option Fast -ErrorAction Stop)
    $first = $rows | Select-Object -First 1
    return [pscustomobject]@{
        Name         = $Name
        Found        = [bool]$first
        Ambiguous    = ($rows.Count -gt 1)
        CollectionID = if ($first) { [string]$first.CollectionID } else { '' }
        MemberCount  = if ($first) { [int]$first.MemberCount } else { 0 }
        IsBuiltIn    = [bool]($first -and ([string]$first.CollectionID) -like 'SMS*')
        IsAllSystems = [bool]($first -and [string]$first.CollectionID -eq 'SMS00001')
    }
}

function Get-CatalogDeployGuard {
    <#
    .SYNOPSIS
        Decides what a deploy to the target collections needs before it may start.
    .DESCRIPTION
        A target that is missing or that has an ambiguous name is refused (Refusal is not empty). A deploy that remediates
        (-Remediate) also needs a second confirm (ExtraConfirm) when a target is All Systems, another built-in collection,
        or has more members than -LargeMemberCount, or has no known member count (MemberCount below 0). Warnings holds one sentence for each reason. A detect-only deploy
        needs no second confirm. Each Target has Name, Found, Ambiguous, CollectionID, MemberCount, IsBuiltIn and IsAllSystems.
    #>
    [CmdletBinding()]
    param(
        [object[]]$Target = @(),
        [bool]$Remediate,
        [ValidateRange(1, 10000000)][int]$LargeMemberCount = 500
    )
    $refusals = [System.Collections.Generic.List[string]]::new()
    $warnings = [System.Collections.Generic.List[string]]::new()
    foreach ($t in @($Target)) {
        if (-not $t.Found) { $refusals.Add(("Collection '{0}' was not found on the site." -f $t.Name)); continue }
        if ($t.Ambiguous) { $refusals.Add(("Collection name '{0}' matches more than one collection. Rename one of them first." -f $t.Name)); continue }
        if (-not $Remediate) { continue }
        if ([int]$t.MemberCount -lt 0) { $warnings.Add(("'{0}': the member count is not known." -f $t.Name)); continue }
        if ($t.IsAllSystems) { $warnings.Add(("'{0}' is All Systems ({1}, {2} members). Every client gets the change." -f $t.Name, $t.CollectionID, $t.MemberCount)) }
        elseif ($t.IsBuiltIn) { $warnings.Add(("'{0}' is a built-in collection ({1}, {2} members)." -f $t.Name, $t.CollectionID, $t.MemberCount)) }
        if (-not $t.IsBuiltIn -and [int]$t.MemberCount -gt $LargeMemberCount) {
            $warnings.Add(("'{0}' has {1} members. The limit for one confirm is {2}." -f $t.Name, $t.MemberCount, $LargeMemberCount))
        }
    }
    return [pscustomobject]@{
        Refusal      = ($refusals -join ' ')
        ExtraConfirm = ($warnings.Count -gt 0)
        Warnings     = [string[]]$warnings
    }
}

function Test-CatalogProduceConflict {
    <#
    .SYNOPSIS
        Returns the names of the configuration items and baselines of an entry that already exist on the site.
    .DESCRIPTION
        A builder creates its items with no check for the name. A second run leaves two items with one name, and the builder
        then reads an array where it expects one id. Returns one text per existing object. A query that fails throws.
    #>
    [CmdletBinding()]
    [OutputType([string[]])]
    param([Parameter(Mandatory)]$Entry)
    $found = [System.Collections.Generic.List[string]]::new()
    if ($Entry.Produces) {
        foreach ($n in @($Entry.Produces.ConfigurationItems)) {
            if ($n -and @(Get-CMConfigurationItem -Name ([string]$n) -Fast -ErrorAction Stop).Count) { $found.Add(("Configuration Item '{0}'" -f $n)) }
        }
        foreach ($n in @($Entry.Produces.ConfigurationBaselines)) {
            if ($n -and @(Get-CMBaseline -Name ([string]$n) -Fast -ErrorAction Stop).Count) { $found.Add(("Configuration Baseline '{0}'" -f $n)) }
        }
    }
    return [string[]]$found
}

function Get-DriftTaggedDescription {
    <#
    .SYNOPSIS
        Returns a baseline description carrying the [ccm:<Id>@<Version>] drift tag.
    .DESCRIPTION
        Idempotent: strips any existing [ccm:...] tag from the description, then appends
        the current one -- so re-deploying a new version replaces the tag rather than
        accumulating duplicates. Keeps the human description intact.
    #>
    param(
        [string]$Existing,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Version
    )
    $tag  = ('[ccm:{0}@{1}]' -f $Id, $Version)
    $base = ([regex]::Replace([string]$Existing, '\s*\[ccm:[^\]]*\]', '')).TrimEnd()
    if ($base) { return "$base $tag" } else { return $tag }
}

function Set-BaselineDriftTag {
    <#
    .SYNOPSIS
        Stamps the [ccm:<Id>@<Version>] drift tag into a configuration baseline's description.
    .DESCRIPTION
        Applied app-side after a builder runs (the builders do not emit this tag), so it can
        also adopt hand-made baselines into the GUI-managed catalog. Reads the current
        description with Get-CMBaseline, wraps it with Get-DriftTaggedDescription, and writes
        it back with Set-CMBaseline. Requires an active CM connection. Returns $true on success.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$BaselineName,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][string]$Version
    )
    try {
        $baseline = Get-CMBaseline -Name $BaselineName -Fast
        if (-not $baseline) {
            Write-Log ("Drift tag: baseline '{0}' not found." -f $BaselineName) -Level WARN
            return $false
        }
        $newDesc = Get-DriftTaggedDescription -Existing ([string]$baseline.LocalizedDescription) -Id $Id -Version $Version
        if (-not $PSCmdlet.ShouldProcess($BaselineName, "Set drift tag [ccm:$Id@$Version]")) { return $false }
        Set-CMBaseline -Name $BaselineName -Description $newDesc -ErrorAction Stop
        Write-Log ("Drift tag set on '{0}': [ccm:{1}@{2}]" -f $BaselineName, $Id, $Version)
        return $true
    } catch {
        Write-Log ("Drift tag failed for '{0}': {1}" -f $BaselineName, $_.Exception.Message) -Level ERROR
        return $false
    }
}

# ---------------------------------------------------------------------------
# Live CI/CB (Phase B)
# ---------------------------------------------------------------------------

function Get-DeployedConfigurationItems {
    <#
    .SYNOPSIS
        Lists configuration items on the connected ConfigMgr site.
    .DESCRIPTION
        Wraps Get-CMConfigurationItem -Fast (-Fast skips lazy properties for grid-speed
        listing). Requires an active CM connection. Returns the raw CI objects.
    #>
    [CmdletBinding()]
    param()
    return @(Get-CMConfigurationItem -Fast)
}

function Get-DeployedConfigurationBaselines {
    <#
    .SYNOPSIS
        Lists configuration baselines on the connected ConfigMgr site.
    .DESCRIPTION
        Wraps Get-CMBaseline -Fast. Requires an active CM connection.
    #>
    [CmdletBinding()]
    param()
    return @(Get-CMBaseline -Fast)
}

function Get-BaselineDeployments {
    <#
    .SYNOPSIS
        Gets the deployments of a configuration baseline, with compliance counts AND enforcement.
    .DESCRIPTION
        Resolves the baseline by name, then merges the two server views of its deployments,
        joined by AssignmentID:
          - Get-CMBaselineDeployment -InputObject $bl -Summary  -> SMS_DeploymentSummary:
            CollectionID/CollectionName, Number* counts, Modification/Summarization times.
          - Get-CMBaselineDeployment -InputObject $bl           -> SMS_BaselineAssignment:
            EnforcementEnabled (the summary object does not carry it).
        Returns one PSCustomObject per deployment. @() if the baseline is not found.
    #>
    param([Parameter(Mandatory)][string]$BaselineName)
    $bl = Get-CMBaseline -Name $BaselineName -Fast
    if (-not $bl) {
        Write-Log ("Get-BaselineDeployments: baseline '{0}' not found." -f $BaselineName) -Level WARN
        return @()
    }
    # Map AssignmentID -> EnforcementEnabled from the assignment objects.
    $enfById = @{}
    foreach ($a in @(Get-CMBaselineDeployment -InputObject $bl)) {
        if ($null -ne $a.AssignmentID) { $enfById[[string]$a.AssignmentID] = [bool]$a.EnforcementEnabled }
    }
    $rows = foreach ($s in @(Get-CMBaselineDeployment -InputObject $bl -Summary)) {
        $key = [string]$s.AssignmentID
        [pscustomobject]@{
            CollectionID       = [string]$s.CollectionID
            CollectionName     = [string]$s.CollectionName
            NumberTargeted     = $s.NumberTargeted
            NumberSuccess      = $s.NumberSuccess
            NumberErrors       = $s.NumberErrors
            NumberInProgress   = $s.NumberInProgress
            NumberUnknown      = $s.NumberUnknown
            ModificationTime   = $s.ModificationTime
            SummarizationTime  = $s.SummarizationTime
            EnforcementEnabled = if ($enfById.ContainsKey($key)) { $enfById[$key] } else { $null }
        }
    }
    return @($rows)
}

function Set-BaselineDeploymentRemediation {
    <#
    .SYNOPSIS
        Toggles enforcement (remediation) on a baseline's deployment to a collection.
    .DESCRIPTION
        Wraps Set-CMBaselineDeployment -EnableEnforcement. Enforcement on = the baseline
        remediates noncompliance on the targeted collection; off = detect-only.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$BaselineName,
        [Parameter(Mandatory)][string]$CollectionName,
        [Parameter(Mandatory)][bool]$EnableEnforcement
    )
    if (-not $PSCmdlet.ShouldProcess("$BaselineName -> $CollectionName", "Set enforcement to $EnableEnforcement")) { return }
    Set-CMBaselineDeployment -BaselineName $BaselineName -CollectionName $CollectionName -EnableEnforcement $EnableEnforcement -ErrorAction Stop
    Write-Log ("Set remediation={0} on '{1}' -> '{2}'." -f $EnableEnforcement, $BaselineName, $CollectionName)
}

function Remove-BaselineDeploymentBulk {
    <#
    .SYNOPSIS
        Removes multiple baseline deployments, collecting per-item results.
    .DESCRIPTION
        Each Deployments entry carries BaselineName + CollectionName. Calls
        Remove-CMBaselineDeployment -Force per entry; a failure on one entry does not stop
        the rest. Returns one result object per entry: Baseline, Collection, Removed (bool), Error.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param([Parameter(Mandatory)][object[]]$Deployments)
    $results = [System.Collections.Generic.List[object]]::new()
    foreach ($d in $Deployments) {
        $bn = [string]$d.BaselineName
        $cn = [string]$d.CollectionName
        if (-not $PSCmdlet.ShouldProcess("$bn -> $cn", 'Remove baseline deployment')) { continue }
        try {
            Remove-CMBaselineDeployment -Name $bn -CollectionName $cn -Force -ErrorAction Stop
            $results.Add([pscustomobject]@{ Baseline = $bn; Collection = $cn; Removed = $true;  Error = $null })
            Write-Log ("Removed deployment '{0}' from '{1}'." -f $bn, $cn)
        } catch {
            $results.Add([pscustomobject]@{ Baseline = $bn; Collection = $cn; Removed = $false; Error = 'See the log file.' })
            Write-Log ("Remove deployment '{0}' from '{1}' failed: {2}" -f $bn, $cn, $_.Exception.Message) -Level ERROR
        }
    }
    return $results.ToArray()
}

function New-BaselineDeployment {
    <#
    .SYNOPSIS
        Deploys a configuration baseline to a collection.
    .DESCRIPTION
        Wraps New-CMBaselineDeployment -Name -CollectionName -EnableEnforcement. Used for
        redeploy (same collection) and reassign (new collection). EnableEnforcement defaults
        to $false (detect-only) so a re-created deployment never silently remediates.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$BaselineName,
        [Parameter(Mandatory)][string]$CollectionName,
        [bool]$EnableEnforcement = $false
    )
    if (-not $PSCmdlet.ShouldProcess("$BaselineName -> $CollectionName", "Deploy baseline (enforcement $EnableEnforcement)")) { return }
    New-CMBaselineDeployment -Name $BaselineName -CollectionName $CollectionName -EnableEnforcement $EnableEnforcement -ErrorAction Stop
    Write-Log ("Deployed baseline '{0}' to '{1}' (enforcement={2})." -f $BaselineName, $CollectionName, $EnableEnforcement)
}

# ---------------------------------------------------------------------------
# Editor (Phase C)
# ---------------------------------------------------------------------------

function Get-ConfigurationItemSettings {
    <#
    .SYNOPSIS
        Returns the compliance settings of a configuration item.
    .DESCRIPTION
        Resolves the CI by name (Get-CMConfigurationItem -Fast) then returns its settings with
        Get-CMComplianceSetting -InputObject (ConfigurationItemSetting objects). Returns @() if
        the CI is not found.
    #>
    param([Parameter(Mandatory)][string]$ConfigurationItemName)
    $ci = Get-CMConfigurationItem -Name $ConfigurationItemName -Fast
    if (-not $ci) {
        Write-Log ("Get-ConfigurationItemSettings: CI '{0}' not found." -f $ConfigurationItemName) -Level WARN
        return @()
    }
    return @(Get-CMComplianceSetting -InputObject $ci)
}

function Add-ConfigurationItemSetting {
    <#
    .SYNOPSIS
        Adds a registry or script compliance setting (and its rule) to a configuration item.
    .DESCRIPTION
        Resolves the CI by name and dispatches to Add-CMComplianceSettingRegistryKeyValue or
        Add-CMComplianceSettingScript, splatting the supplied parameter bag. The cmdlets create a
        new CI version server-side. Enum-typed values (Hive, DataType, ExpressionOperator,
        NoncomplianceSeverity, *ScriptLanguage) may be passed by their string names.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ConfigurationItemName,
        [Parameter(Mandatory)][ValidateSet('Registry', 'Script')][string]$SettingType,
        [Parameter(Mandatory)][hashtable]$Parameters
    )
    $ci = Get-CMConfigurationItem -Name $ConfigurationItemName -Fast
    if (-not $ci) { throw "Configuration item '$ConfigurationItemName' not found." }
    if (-not $PSCmdlet.ShouldProcess($ConfigurationItemName, "Add $SettingType setting")) { return }
    if ($SettingType -eq 'Registry') {
        Add-CMComplianceSettingRegistryKeyValue -InputObject $ci @Parameters -ErrorAction Stop
    } else {
        Add-CMComplianceSettingScript -InputObject $ci @Parameters -ErrorAction Stop
    }
    Write-Log ("Added {0} setting to CI '{1}'." -f $SettingType, $ConfigurationItemName)
}

function Set-ConfigurationItemSetting {
    <#
    .SYNOPSIS
        Updates an existing registry or script compliance setting on a configuration item.
    .DESCRIPTION
        Dispatches to Set-CMComplianceSettingRegistryKeyValue or Set-CMComplianceSettingScript,
        splatting the supplied changes (-SettingName identifies the setting). The cmdlets create a
        new CI version server-side.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ConfigurationItemName,
        [Parameter(Mandatory)][string]$SettingName,
        [Parameter(Mandatory)][ValidateSet('Registry', 'Script')][string]$SettingType,
        [hashtable]$Changes = @{}
    )
    $ci = Get-CMConfigurationItem -Name $ConfigurationItemName -Fast
    if (-not $ci) { throw "Configuration item '$ConfigurationItemName' not found." }
    if (-not $PSCmdlet.ShouldProcess("$ConfigurationItemName / $SettingName", "Update $SettingType setting")) { return }
    if ($SettingType -eq 'Registry') {
        Set-CMComplianceSettingRegistryKeyValue -InputObject $ci -SettingName $SettingName @Changes -ErrorAction Stop
    } else {
        Set-CMComplianceSettingScript -InputObject $ci -SettingName $SettingName @Changes -ErrorAction Stop
    }
    Write-Log ("Updated setting '{0}' on CI '{1}'." -f $SettingName, $ConfigurationItemName)
}

function Remove-ConfigurationItemSetting {
    <#
    .SYNOPSIS
        Removes a compliance setting from a configuration item.
    .DESCRIPTION
        Resolves the CI by name and removes the named setting with Remove-CMComplianceSetting -Force.
        Returns $true on success, $false if the CI is not found.
    #>
    [CmdletBinding(SupportsShouldProcess)]
    param(
        [Parameter(Mandatory)][string]$ConfigurationItemName,
        [Parameter(Mandatory)][string]$SettingName
    )
    $ci = Get-CMConfigurationItem -Name $ConfigurationItemName -Fast
    if (-not $ci) {
        Write-Log ("Remove-ConfigurationItemSetting: CI '{0}' not found." -f $ConfigurationItemName) -Level WARN
        return $false
    }
    if (-not $PSCmdlet.ShouldProcess("$ConfigurationItemName / $SettingName", 'Remove setting')) { return $false }
    Remove-CMComplianceSetting -InputObject $ci -SettingName $SettingName -Force -ErrorAction Stop
    Write-Log ("Removed setting '{0}' from CI '{1}'." -f $SettingName, $ConfigurationItemName)
    return $true
}

# ---------------------------------------------------------------------------
# Auditing / drift (Phase D)
# ---------------------------------------------------------------------------

function Get-CcmDriftStatus {
    <#
    .SYNOPSIS
        Compares a deployed baseline's tagged version against the catalog version.
    .DESCRIPTION
        Pure comparison: returns 'Untagged' (no [ccm:] tag), 'NotInCatalog' (tag Id not found
        in the catalog), 'Drifted' (versions differ), or 'InSync'.
    #>
    param([string]$DeployedVersion, [string]$CatalogVersion)
    if (-not $DeployedVersion) { return 'Untagged' }
    if (-not $CatalogVersion) { return 'NotInCatalog' }
    if ($CatalogVersion -eq $DeployedVersion) { return 'InSync' }
    return 'Drifted'
}

function Get-DriftReport {
    <#
    .SYNOPSIS
        Reports drift between deployed configuration baselines and the catalog.
    .DESCRIPTION
        Reads each live baseline's [ccm:<Id>@<Version>] tag (embedded in its description by
        Set-BaselineDriftTag), looks the Id up in the catalog, and compares versions. Returns
        one row per baseline: Baseline, Id, DeployedVersion, CatalogVersion, Status.
        Requires an active CM connection plus a local catalog clone.
    #>
    param([Parameter(Mandatory)][string]$CatalogPath)
    $catalog = @{}
    foreach ($e in @(Get-CatalogIndex -CatalogPath $CatalogPath)) {
        if ($e.Id) { $catalog[[string]$e.Id] = if ($e.Metadata) { [string]$e.Metadata.Version } else { '' } }
    }
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($cb in @(Get-CMBaseline -Fast)) {
        $name = [string]$cb.LocalizedDisplayName
        $desc = [string]$cb.LocalizedDescription
        $id = ''; $ver = ''
        if ($desc -match '\[ccm:([^@\]]+)@([^\]]+)\]') { $id = $Matches[1]; $ver = $Matches[2] }
        $catVer = if ($id -and $catalog.ContainsKey($id)) { $catalog[$id] } else { '' }
        $rows.Add([pscustomobject]@{
                Baseline        = $name
                Id              = $id
                DeployedVersion = $ver
                CatalogVersion  = $catVer
                Status          = (Get-CcmDriftStatus -DeployedVersion $ver -CatalogVersion $catVer)
            })
    }
    Write-Log ("Drift report: {0} baselines checked against catalog." -f $rows.Count)
    return $rows.ToArray()
}

function Get-ComplianceSummary {
    <#
    .SYNOPSIS
        Per-baseline / per-collection compliance rollup from baseline deployments.
    .DESCRIPTION
        For each baseline (optionally filtered by name) and each of its deployments, returns
        Targeted / Compliant / Error / Unknown counts and a CompliancePercent, from the
        SMS_DeploymentSummary numbers (Get-CMBaselineDeployment). Requires a CM connection.
    #>
    param([string]$BaselineName)
    $cbs = if ($BaselineName) { @(Get-CMBaseline -Name $BaselineName -Fast) } else { @(Get-CMBaseline -Fast) }
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($cb in $cbs) {
        # The summary objects carry the counts, the collection name and the modification time.
        # The assignment objects (without -Summary) have none of them.
        foreach ($d in @(Get-CMBaselineDeployment -InputObject $cb -Summary)) {
            $targeted = [int]$d.NumberTargeted
            $compliant = [int]$d.NumberSuccess
            $pct = if ($targeted -gt 0) { [math]::Round(100.0 * $compliant / $targeted, 1) } else { 0 }
            $rows.Add([pscustomobject]@{
                    Baseline          = [string]$cb.LocalizedDisplayName
                    Collection        = [string]$d.CollectionName
                    Targeted          = $targeted
                    Compliant         = $compliant
                    Error             = [int]$d.NumberErrors
                    Unknown           = [int]$d.NumberUnknown
                    CompliancePercent = $pct
                    LastModified      = $d.ModificationTime
                })
        }
    }
    return $rows.ToArray()
}

function Get-EvaluationFreshness {
    <#
    .SYNOPSIS
        Flags baseline deployments whose summary has not updated within StaleDays.
    .DESCRIPTION
        Uses the deployment summary's ModificationTime as a freshness signal: any deployment
        older than StaleDays (default 7) is flagged IsStale. Pass -AsOf to fix "now" (testing).
        NOTE: this is deployment-summary freshness, not per-host last-evaluation. True per-host
        freshness (SMS_CI_CurrentComplianceStatus.LastComplianceMessageTime) is a future
        enhancement requiring a direct WMI query.
    #>
    param([int]$StaleDays = 7, [datetime]$AsOf = (Get-Date))
    $threshold = $AsOf.AddDays(- [math]::Abs($StaleDays))
    $rows = [System.Collections.Generic.List[object]]::new()
    foreach ($cb in @(Get-CMBaseline -Fast)) {
        foreach ($d in @(Get-CMBaselineDeployment -InputObject $cb -Summary)) {
            $mod = $d.ModificationTime
            $modDt = if ($mod -is [datetime]) { $mod } else { $null }
            $isStale = ($null -ne $modDt) -and ($modDt -lt $threshold)
            $rows.Add([pscustomobject]@{
                    Baseline    = [string]$cb.LocalizedDisplayName
                    Collection  = [string]$d.CollectionName
                    LastSummary = $modDt
                    IsStale     = $isStale
                })
        }
    }
    return $rows.ToArray()
}

function Export-ComplianceReport {
    <#
    .SYNOPSIS
        Writes a set of report rows to a CSV file.
    .DESCRIPTION
        Thin wrapper over Export-Csv for the compliance / drift / freshness rows. Creates the
        parent directory if needed. Returns the path written.
    #>
    param(
        [Parameter(Mandatory)][object[]]$Rows,
        [Parameter(Mandatory)][string]$Path
    )
    $parent = Split-Path -Path $Path -Parent
    if ($parent -and -not (Test-Path -LiteralPath $parent)) { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    $Rows | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding UTF8
    Write-Log ("Exported {0} report rows to {1}." -f @($Rows).Count, $Path)
    return $Path
}


# =============================================================================
# Per-site data (Q-112f). Small functions that the start script and the tests call without a window.
# =============================================================================

function Resolve-CcmReportsFolder {
    <#
    .SYNOPSIS
        Returns the folder for exports: the reports store of the active site, or Reports beside the script with no site.
    .PARAMETER ToolRoot
        The folder of the start script.
    .PARAMETER Site
        The result of Resolve-SuiteToolSite. $null or an inactive site gives the old folder.
    .PARAMETER Create
        Create the folder when it does not exist.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param(
        [Parameter(Mandatory)][string]$ToolRoot,
        $Site,
        [switch]$Create
    )
    $legacy = Join-Path $ToolRoot 'Reports'
    $path = $legacy
    if ($Site -and $Site.Active) { $path = Resolve-SuiteToolPath -Site $Site -Name 'reports' -LegacyPath $legacy }
    if ($Create -and -not (Test-Path -LiteralPath $path)) { [void](New-Item -ItemType Directory -Path $path -Force) }
    return $path
}

function Get-CcmNormalizedPath {
    # A path in one form for a comparison: full, no trailing separator. The text itself when it is not a valid path.
    [OutputType([string])]
    param([string]$Path)
    $p = $Path.Trim()
    try { $p = [IO.Path]::GetFullPath($p) } catch { $null = $_ }
    return $p.TrimEnd('\', '/')
}

function ConvertTo-CcmCatalogPref {
    <#
    .SYNOPSIS
        Returns the catalog path to store in the prefs: empty for the shipped Catalog folder and for a stale path.
    .DESCRIPTION
        An empty value means the Catalog folder beside the script. A value that equals that folder is the old default and
        counts as empty. With -OnRead, a value that points to a Catalog folder of an install folder of this tool that does
        not exist any more (its drive is there, the folder is gone) is stale after a move and also counts as empty. A path on
        a drive that is not there at the moment, and a UNC path, is never stale. Any other value is a choice of the user and stays.
    .PARAMETER OnRead
        Apply the stale rule. Do not use it when the value is written: a value that the user typed stays as typed.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Value, [Parameter(Mandatory)][string]$ToolRoot, [switch]$OnRead)
    if ([string]::IsNullOrWhiteSpace($Value)) { return '' }
    $v = Get-CcmNormalizedPath -Path $Value
    $shipped = Get-CcmNormalizedPath -Path (Join-Path $ToolRoot 'Catalog')
    if ($v.Equals($shipped, [StringComparison]::OrdinalIgnoreCase)) { return '' }
    $qualifier = ''
    if ($v -match '^[A-Za-z]:') { $qualifier = $v.Substring(0, 2) + '\' }
    if ($OnRead -and $qualifier -and (Test-Path -LiteralPath $qualifier) -and -not (Test-Path -LiteralPath $v)) {
        $leaf = [regex]::Escape((Split-Path -Path $ToolRoot.TrimEnd('\', '/') -Leaf))
        if ($v -imatch ('[\\/](collection-and-compliance-manager|' + $leaf + ')[\\/]Catalog$')) { return '' }
    }
    return $Value.Trim()
}

function Resolve-CcmCatalogPath {
    <#
    .SYNOPSIS
        Returns the catalog folder in use: the path of the user, else the shipped Catalog folder, else an empty text.
    #>
    [CmdletBinding()]
    [OutputType([string])]
    param([string]$Pref, [Parameter(Mandatory)][string]$ToolRoot)
    $p = ConvertTo-CcmCatalogPref -Value $Pref -ToolRoot $ToolRoot -OnRead
    if ($p) { return $p }
    $bundled = Join-Path $ToolRoot 'Catalog'
    if (Test-Path -LiteralPath $bundled) { return $bundled }
    return ''
}
