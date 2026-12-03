Set-StrictMode -Version Latest

function New-JatMainWindow {
    [CmdletBinding()]
    param()

    $xaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Job Tracker" Height="760" Width="1250"
        MinHeight="560" MinWidth="1200" WindowStartupLocation="CenterScreen"
        Background="#F3F5F8" FontFamily="Segoe UI">
  <DockPanel x:Name="RootDockPanel" Background="#F3F5F8">
    <Border x:Name="HeaderBorder" DockPanel.Dock="Top" Background="#202B3C" Padding="18">
      <DockPanel>
        <StackPanel>
          <TextBlock Text="JOB TRACKER" Foreground="White" FontSize="20" FontWeight="SemiBold"/>
          <TextBlock Text="Simple job tracking" Foreground="#C8D2E0" FontSize="12" Margin="0,3,0,0"/>
        </StackPanel>
        <StackPanel Orientation="Horizontal" HorizontalAlignment="Right" VerticalAlignment="Center">
          <Border x:Name="EnvironmentBadge" Background="#D7F5E5" CornerRadius="4" Padding="10,7" Margin="0,0,10,0">
            <TextBlock x:Name="EnvironmentBadgeText" Text="PROD" Foreground="#14532D" FontWeight="Bold" FontSize="11"/>
          </Border>
          <Button x:Name="SwitchDatabaseButton" Content="Switch HOMOL" Padding="12,8" Margin="0,0,12,0"/>
          <Button x:Name="AddButton" Content="+ Add job posting" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="ManualAddButton" Content="Add manually" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="EditButton" Content="Edit selected" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="SavedPageButton" Content="Import saved page" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="DeleteSelectedTestButton" Content="Delete selected (HOMOL)" Padding="14,8" Margin="0,0,8,0" Visibility="Collapsed" Background="#FDE2E2" Foreground="#991B1B" ToolTip="Deletes only the selected row from the TEST database. Archived HTML files are preserved."/>
          <Button x:Name="StatusButton" Content="Change status" Padding="14,8" Margin="0,0,8,0"/>
          <Button x:Name="ExportButton" Content="Export to Excel" Padding="14,8"/>
        </StackPanel>
      </DockPanel>
    </Border>
    <Grid x:Name="MainContentGrid" Margin="18" Background="#F3F5F8">
      <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
      <UniformGrid Columns="4" Margin="0,0,0,14">
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="TOTAL" Foreground="#667085" FontSize="11"/><TextBlock x:Name="TotalText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="ACTIVE" Foreground="#667085" FontSize="11"/><TextBlock x:Name="ActiveText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14" Margin="0,0,10,0">
          <StackPanel><TextBlock Text="INTERVIEWS" Foreground="#667085" FontSize="11"/><TextBlock x:Name="InterviewText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
        <Border Background="White" CornerRadius="6" Padding="14">
          <StackPanel><TextBlock Text="REJECTED" Foreground="#667085" FontSize="11"/><TextBlock x:Name="RejectedText" Text="0" FontSize="16" FontWeight="SemiBold"/></StackPanel>
        </Border>
      </UniformGrid>
      <Border Grid.Row="1" Background="White" CornerRadius="6" Padding="10">
        <DataGrid x:Name="ApplicationsGrid" AutoGenerateColumns="False" IsReadOnly="True"
                  CanUserAddRows="False" CanUserDeleteRows="False" SelectionMode="Single"
                  HeadersVisibility="Column" GridLinesVisibility="Horizontal"
                  AlternatingRowBackground="#F7F9FC" RowHeight="34">
          <DataGrid.Columns>
            <DataGridTextColumn Header="Company" Binding="{Binding Company}" Width="1.2*"/>
            <DataGridTextColumn Header="Job title" Binding="{Binding JobTitle}" Width="1.5*"/>
            <DataGridTextColumn Header="Location" Binding="{Binding Location}" Width="*"/>
            <DataGridTextColumn Header="Location check" Binding="{Binding LocationReview}" Width="105"/>
            <DataGridTextColumn Header="Reference" Binding="{Binding Reference}" Width="110"/>
            <DataGridTextColumn Header="Published" Binding="{Binding PublishedDateDisplay}" Width="105"/>
            <DataGridTextColumn Header="Candidate date" Binding="{Binding CandidateDateDisplay}" Width="105"/>
            <DataGridTemplateColumn Header="Source" Width="105">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <Button Content="{Binding Source}" Tag="PrimarySource" Padding="3,1"
                          Background="Transparent" BorderThickness="0" Foreground="#1769AA"
                          Cursor="Hand" HorizontalAlignment="Left" ToolTip="Open the archived primary-source HTML page"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTemplateColumn Header="Secondary source" Width="125">
              <DataGridTemplateColumn.CellTemplate>
                <DataTemplate>
                  <Button Content="{Binding SourceSecondary}" Tag="SecondarySource" Padding="3,1"
                          Background="Transparent" BorderThickness="0" Foreground="#1769AA"
                          Cursor="Hand" HorizontalAlignment="Left" ToolTip="Open the archived secondary-source HTML page"/>
                </DataTemplate>
              </DataGridTemplateColumn.CellTemplate>
            </DataGridTemplateColumn>
            <DataGridTextColumn Header="Status" Binding="{Binding Status}" Width="150"/>
          </DataGrid.Columns>
        </DataGrid>
      </Border>
      <TextBlock Grid.Row="2" Text="Double-click a row to view the full job posting." Foreground="#667085" Margin="2,10,0,0"/>
    </Grid>
  </DockPanel>
</Window>
'@

    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    return [Windows.Markup.XamlReader]::Load($reader)
}

function Start-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $startGui = $Context['StartGui']
    if ($startGui -isnot [scriptblock]) {
        throw 'Interface.GUI requires a StartGui callback supplied by the application host.'
    }

    $receiveChromeRequest = $Context['ReceiveChromeRequest']
    $submitEngineRequest = $Context['SubmitEngineRequest']
    if ($receiveChromeRequest -isnot [scriptblock]) {
        throw 'Interface.GUI requires an Engine-mediated Chrome request receiver.'
    }
    if ($submitEngineRequest -isnot [scriptblock]) {
        throw 'Interface.GUI requires an Engine request submission callback.'
    }

    $script:JatGuiRunning = $true
    $createWindowCommand = Get-Command -Name 'New-JatMainWindow' -CommandType Function -ErrorAction Stop
    $createMainWindow = {
        & $createWindowCommand
    }.GetNewClosure()

    $connectMainWindowCommand = Get-Command -Name 'Connect-JatMainWindow' -CommandType Function -ErrorAction Stop
    $connectMainWindow = {
        param([System.Windows.Window]$Window, [hashtable]$Handlers)
        & $connectMainWindowCommand -Window $Window -Handlers $Handlers
    }.GetNewClosure()

    $guiContext = @{
        ReceiveChromeRequest = $receiveChromeRequest
        SubmitEngineRequest = $submitEngineRequest
        CreateMainWindow = $createMainWindow
        ConnectMainWindow = $connectMainWindow
        PipeName = [string]$Context['PipeName']
        ProjectRoot = [string]$Context['ProjectRoot']
    }

    try {
        $result = & $startGui -GuiContext $guiContext
        return [PSCustomObject]@{
            ServiceId = 'Interface.GUI'
            Status = 'Stopped'
            Result = $result
        }
    }
    finally {
        $script:JatGuiRunning = $false
    }
}

function Stop-JatService {
    [CmdletBinding()]
    param([Parameter()][hashtable]$Context = @{})

    $stopGui = $Context['StopGui']
    if ($stopGui -is [scriptblock]) {
        & $stopGui
    }
    $script:JatGuiRunning = $false
}

function Test-JatGuiServiceRunning {
    [CmdletBinding()]
    param()
    return [bool]$script:JatGuiRunning
}


function Connect-JatMainWindow {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Window,
        [Parameter(Mandatory)][hashtable]$Handlers
    )

    $requiredControls = @(
        'ApplicationsGrid', 'TotalText', 'ActiveText', 'InterviewText', 'RejectedText',
        'SwitchDatabaseButton', 'AddButton', 'ManualAddButton', 'EditButton',
        'SavedPageButton', 'DeleteSelectedTestButton', 'StatusButton', 'ExportButton'
    )
    $controls = @{}
    foreach ($name in $requiredControls) {
        $control = $Window.FindName($name)
        if ($null -eq $control) {
            throw "Interface.GUI: required control '$name' was not found in the main window."
        }
        $controls[$name] = $control
    }

    $eventMap = @{
        SwitchDatabaseButton = 'SwitchDatabase'
        AddButton = 'Add'
        ManualAddButton = 'ManualAdd'
        EditButton = 'Edit'
        SavedPageButton = 'SavedPage'
        DeleteSelectedTestButton = 'DeleteSelectedTest'
        StatusButton = 'Status'
        ExportButton = 'Export'
    }
    foreach ($controlName in $eventMap.Keys) {
        $handlerName = $eventMap[$controlName]
        $handler = $Handlers[$handlerName]
        if ($handler -isnot [scriptblock]) {
            throw "Interface.GUI: event handler '$handlerName' is required."
        }
        $controls[$controlName].Add_Click($handler)
    }

    $grid = $controls['ApplicationsGrid']
    $gridClickHandler = $Handlers['GridCellButtonClick']
    $gridDoubleClickHandler = $Handlers['GridDoubleClick']
    if ($gridClickHandler -isnot [scriptblock] -or $gridDoubleClickHandler -isnot [scriptblock]) {
        throw 'Interface.GUI requires grid-cell and grid-double-click handlers.'
    }
    $grid.AddHandler(
        [System.Windows.Controls.Button]::ClickEvent,
        [System.Windows.RoutedEventHandler]$gridClickHandler
    )
    $grid.Add_MouseDoubleClick($gridDoubleClickHandler)

    return [PSCustomObject]@{
        Grid = $grid
        TotalText = $controls['TotalText']
        ActiveText = $controls['ActiveText']
        InterviewText = $controls['InterviewText']
        RejectedText = $controls['RejectedText']
    }
}

Export-ModuleMember -Function @(
    'Start-JatService',
    'Stop-JatService',
    'Test-JatGuiServiceRunning',
    'New-JatMainWindow',
    'Connect-JatMainWindow'
)
