Set-StrictMode -Version Latest

$script:JatGuiModalDepth = 0

function Enter-JatGuiModalScope {
    $script:JatGuiModalDepth++
}

function Exit-JatGuiModalScope {
    if ($script:JatGuiModalDepth -gt 0) {
        $script:JatGuiModalDepth--
    }
}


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


function New-JatDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][ValidateSet('Import','ManualEntry','EditApplication','Status')][string]$DialogType,
        [Parameter()][AllowNull()][System.Windows.Window]$Owner
    )

    $xaml = switch ($DialogType) {
        'Import' { @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add application" Height="700" Width="760"
        WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="14">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <TabControl x:Name="ImportTabs" Grid.Row="0">
      <TabItem Header="From URL">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Job posting address (used only during import)" FontWeight="SemiBold"/>
          <DockPanel Grid.Row="1" Margin="0,6,0,10">
            <Button x:Name="FetchButton" Content="Analyze" Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
            <TextBox x:Name="UrlBox" Height="28" VerticalContentAlignment="Center"/>
          </DockPanel>
          <TextBlock Grid.Row="2" Text="Automatic import depends on website access. If the site blocks access, capture the announcement with the JobApplicationTracker Chrome extension, then import the saved HTML page." TextWrapping="Wrap" Foreground="DimGray"/>
        </Grid>
      </TabItem>
      <TabItem Header="Paste text">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Website address (optional; used only to identify the source):" FontWeight="SemiBold"/>
          <TextBox x:Name="PasteUrlBox" Grid.Row="1" Height="28" Margin="0,6,0,8" VerticalContentAlignment="Center"/>
          <TextBox x:Name="PasteBox" Grid.Row="2" AcceptsReturn="True" TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"/>
        </Grid>
      </TabItem>
      <TabItem Header="HTML / TXT file">
        <Grid Margin="12">
          <Grid.RowDefinitions><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/></Grid.RowDefinitions>
          <TextBlock Text="Select an HTML page captured with the JobApplicationTracker Chrome extension." FontWeight="SemiBold"/>
          <DockPanel Grid.Row="1" Margin="0,8,0,6">
            <Button x:Name="BrowseButton" Content="Browse..." Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
            <TextBox x:Name="FileBox" IsReadOnly="True" Height="28" VerticalContentAlignment="Center"/>
          </DockPanel>
          <TextBlock x:Name="SavedFolderText" Grid.Row="2" Text="Saved pages folder:" TextWrapping="Wrap" Foreground="DimGray" Margin="0,0,0,8"/>
          <StackPanel Grid.Row="3" Margin="0,0,0,8">
            <TextBlock Text="Website address (optional; used only if it cannot be detected in the page):" Margin="0,0,0,4"/>
            <TextBox x:Name="FileUrlBox" Height="27" VerticalContentAlignment="Center"/>
          </StackPanel>
          <TextBlock Grid.Row="4" Text="Capture the complete announcement as HTML with the JobApplicationTracker Chrome extension, then select it here. PDF files are not supported yet." TextWrapping="Wrap" Foreground="DimGray"/>
        </Grid>
      </TabItem>
    </TabControl>
    <Border Grid.Row="1" BorderBrush="#D0D5DD" BorderThickness="1" CornerRadius="5" Padding="10" Margin="0,10,0,0">
      <StackPanel>
        <TextBlock Text="Extraction preview (read-only)" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <TextBox x:Name="PreviewBox" Height="112" IsReadOnly="True" AcceptsReturn="True"
                 TextWrapping="Wrap" VerticalScrollBarVisibility="Auto"
                 Background="#F8FAFC" BorderThickness="0"/>
      </StackPanel>
    </Border>
    <StackPanel Grid.Row="2" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,12,0,0">
      <Button x:Name="CancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="SaveButton" Content="Import and save" Width="170" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@ }
        'ManualEntry' { @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Add application manually" Height="650" Width="720"
        MinHeight="580" MinWidth="620" WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="150"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="*"/>
      </Grid.RowDefinitions>
      <TextBlock Grid.Row="0" Grid.ColumnSpan="2" Text="Required fields are marked with *. The HTML page is required and will be archived with this application." TextWrapping="Wrap" Foreground="#667085" Margin="0,0,0,16"/>
      <TextBlock Grid.Row="1" Text="Job title *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualJobTitle" Grid.Row="1" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="2" Text="Company" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualCompany" Grid.Row="2" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="3" Text="Location" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualLocation" Grid.Row="3" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="4" Text="Reference" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualReference" Grid.Row="4" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="5" Text="Published date" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualPublishedDate" Grid.Row="5" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="Optional; format français JJ/MM/AAAA, par exemple 03/11/2026"/>
      <TextBlock Grid.Row="6" Text="Candidate date *" VerticalAlignment="Center" Margin="0,5"/>
      <DatePicker x:Name="ManualCandidateDate" Grid.Row="6" Grid.Column="1" Height="30" Margin="0,4" SelectedDateFormat="Short"/>
      <TextBlock Grid.Row="7" Text="Source *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="ManualSource" Grid.Row="7" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="For example: Apec, Hellowork, Indeed, France Travail"/>
      <StackPanel Grid.Row="8" Grid.ColumnSpan="2" Margin="0,12,0,0">
        <TextBlock Text="Job posting HTML file (.htm / .html) *" FontWeight="SemiBold" Margin="0,0,0,6"/>
        <DockPanel>
          <Button x:Name="ManualBrowseButton" Content="Browse..." Width="110" DockPanel.Dock="Right" Margin="8,0,0,0"/>
          <TextBox x:Name="ManualHtmlPath" Height="30" IsReadOnly="True" VerticalContentAlignment="Center"/>
        </DockPanel>
      </StackPanel>
    </Grid>
    <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="ManualCancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="ManualSaveButton" Content="Save application" Width="150" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@ }
        'Status' { @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Change application status" Width="390" Height="220"
        WindowStartupLocation="CenterOwner" ResizeMode="NoResize">
  <StackPanel Margin="16">
    <TextBlock Text="New status" Margin="0,0,0,6"/>
    <ComboBox x:Name="StatusCombo" Margin="0,0,0,10"/>
    <TextBlock x:Name="RefusalLabel" Text="If rejected: who declined?" Margin="0,0,0,6"/>
    <ComboBox x:Name="RefusalCombo" Margin="0,0,0,12"/>
    <Button x:Name="StatusSaveButton" Content="Save" Width="110" HorizontalAlignment="Right"/>
  </StackPanel>
</Window>
'@ }
        'EditApplication' { @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Edit application" Height="610" Width="720"
        MinHeight="560" MinWidth="620" WindowStartupLocation="CenterOwner" ResizeMode="CanResize">
  <Grid Margin="16">
    <Grid.RowDefinitions><RowDefinition Height="*"/><RowDefinition Height="Auto"/></Grid.RowDefinitions>
    <Grid Grid.Row="0">
      <Grid.ColumnDefinitions><ColumnDefinition Width="155"/><ColumnDefinition Width="*"/></Grid.ColumnDefinitions>
      <Grid.RowDefinitions>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
        <RowDefinition Height="Auto"/><RowDefinition Height="Auto"/><RowDefinition Height="Auto"/>
      </Grid.RowDefinitions>
      <TextBlock Grid.ColumnSpan="2" Text="Correct the application details below. Fields marked * are required." TextWrapping="Wrap" Foreground="#667085" Margin="0,0,0,16"/>
      <TextBlock Grid.Row="1" Text="Job title *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditJobTitle" Grid.Row="1" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="2" Text="Company" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditCompany" Grid.Row="2" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="3" Text="Location" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditLocation" Grid.Row="3" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="4" Text="Reference" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditReference" Grid.Row="4" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="5" Text="Published date" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditPublishedDate" Grid.Row="5" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center" ToolTip="Format français JJ/MM/AAAA, par exemple 03/11/2026"/>
      <TextBlock Grid.Row="6" Text="Candidate date *" VerticalAlignment="Center" Margin="0,5"/>
      <DatePicker x:Name="EditCandidateDate" Grid.Row="6" Grid.Column="1" Height="30" Margin="0,4" SelectedDateFormat="Short"/>
      <TextBlock Grid.Row="7" Text="Source *" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditSource" Grid.Row="7" Grid.Column="1" Height="30" Margin="0,4" VerticalContentAlignment="Center"/>
      <TextBlock Grid.Row="8" Text="HTML file" VerticalAlignment="Center" Margin="0,5"/>
      <TextBox x:Name="EditHtmlPath" Grid.Row="8" Grid.Column="1" Height="30" Margin="0,4" IsReadOnly="True" VerticalContentAlignment="Center" ToolTip="The archived HTML file remains associated with this application."/>
    </Grid>
    <StackPanel Grid.Row="1" Orientation="Horizontal" HorizontalAlignment="Right" Margin="0,18,0,0">
      <Button x:Name="EditCancelButton" Content="Cancel" Width="100" Margin="0,0,8,0"/>
      <Button x:Name="EditSaveButton" Content="Save changes" Width="130" IsDefault="True"/>
    </StackPanel>
  </Grid>
</Window>
'@ }
        default { throw "Unknown GUI dialog type: $DialogType" }
    }

    $reader = New-Object System.Xml.XmlNodeReader ([xml]$xaml)
    $window = [Windows.Markup.XamlReader]::Load($reader)
    if ($null -ne $Owner) {
        $window.Owner = $Owner
    }
    return $window
}


function Show-JatStatusDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Owner,
        [Parameter(Mandatory)][object]$Application,
        [Parameter(Mandatory)][scriptblock]$OnSave
    )

    $window = New-JatDialog -DialogType 'Status'
    $window.Title = "Change status - $($Application.Company)"
    $window.Owner = $Owner
    $statusCombo = $window.FindName('StatusCombo')
    $refusalLabel = $window.FindName('RefusalLabel')
    $refusalCombo = $window.FindName('RefusalCombo')
    $saveButton = $window.FindName('StatusSaveButton')

    $statusCombo.ItemsSource = @('To review','Applied','Awaiting response','Interview','Rejected','Accepted')
    $statusCombo.SelectedItem = [string]$Application.Status
    $refusalCombo.ItemsSource = @('Recruiter','Candidate')
    $refusalCombo.SelectedItem = [string]$Application.RefusalBy

    $statusCombo.Add_SelectionChanged({
        $refusalCombo.IsEnabled = ($statusCombo.SelectedItem -eq 'Rejected')
        $refusalLabel.IsEnabled = $refusalCombo.IsEnabled
    })
    $refusalCombo.IsEnabled = ([string]$Application.Status -eq 'Rejected')
    $refusalLabel.IsEnabled = $refusalCombo.IsEnabled

    $saveButton.Add_Click({
        if ($statusCombo.SelectedItem -eq 'Rejected' -and -not $refusalCombo.SelectedItem) {
            [System.Windows.MessageBox]::Show(
                'Select who declined the application.',
                'Missing information',
                'OK',
                'Warning'
            ) | Out-Null
            return
        }

        $selection = [PSCustomObject]@{
            Status = [string]$statusCombo.SelectedItem
            RefusalBy = [string]$refusalCombo.SelectedItem
        }
        try {
            & $OnSave $selection
            $window.DialogResult = $true
            $window.Close()
        } catch {
            [System.Windows.MessageBox]::Show(
                $_.Exception.Message,
                'Status update failed',
                'OK',
                'Warning'
            ) | Out-Null
        }
    }.GetNewClosure())

    Enter-JatGuiModalScope
    try {
        $null = $window.ShowDialog()
    } finally {
        Exit-JatGuiModalScope
    }
}


function Show-JatManualEntryDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Owner,
        [Parameter(Mandatory)][string]$SavedPagesPath,
        [Parameter(Mandatory)][scriptblock]$OnSave
    )

    $dialog = New-JatDialog -DialogType 'ManualEntry'
    $dialog.Owner = $Owner

    $jobTitleBox = $dialog.FindName('ManualJobTitle')
    $companyBox = $dialog.FindName('ManualCompany')
    $locationBox = $dialog.FindName('ManualLocation')
    $referenceBox = $dialog.FindName('ManualReference')
    $publishedDateBox = $dialog.FindName('ManualPublishedDate')
    $candidateDatePicker = $dialog.FindName('ManualCandidateDate')
    $sourceBox = $dialog.FindName('ManualSource')
    $htmlPathBox = $dialog.FindName('ManualHtmlPath')
    $candidateDatePicker.SelectedDate = (Get-Date).Date

    $dialog.FindName('ManualBrowseButton').Add_Click({
        $picker = New-Object Microsoft.Win32.OpenFileDialog
        $picker.Title = 'Select the saved job posting HTML page'
        $picker.Filter = 'HTML pages (*.htm;*.html)|*.htm;*.html|All files (*.*)|*.*'
        $picker.CheckFileExists = $true
        if (Test-Path -LiteralPath $SavedPagesPath -PathType Container) {
            $picker.InitialDirectory = $SavedPagesPath
        }
        if ($picker.ShowDialog($dialog)) {
            $htmlPathBox.Text = $picker.FileName
        }
    }.GetNewClosure())

    $dialog.FindName('ManualCancelButton').Add_Click({
        $dialog.DialogResult = $false
        $dialog.Close()
    }.GetNewClosure())

    $dialog.FindName('ManualSaveButton').Add_Click({
        try {
            $formData = [PSCustomObject]@{
                Company = $companyBox.Text.Trim()
                JobTitle = $jobTitleBox.Text.Trim()
                Location = $locationBox.Text.Trim()
                Reference = $referenceBox.Text.Trim()
                PublishedDate = $publishedDateBox.Text.Trim()
                CandidateDate = if ($candidateDatePicker.SelectedDate) {
                    ([datetime]$candidateDatePicker.SelectedDate).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                } else { '' }
                Source = $sourceBox.Text.Trim()
                HtmlFilePath = $htmlPathBox.Text.Trim()
                AllowPotentialDuplicate = $false
            }

            $result = & $OnSave $formData
            if ($result.Status -eq 'RequiresConfirmation') {
                $answer = [System.Windows.MessageBox]::Show(
                    [string]$result.Message,
                    'Possible duplicate',
                    'YesNo',
                    'Warning'
                )
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                $formData.AllowPotentialDuplicate = $true
                $result = & $OnSave $formData
            }

            if ($result.Status -eq 'Duplicate') {
                [System.Windows.MessageBox]::Show(
                    [string]$result.Message,
                    'Duplicate application',
                    'OK',
                    'Information'
                ) | Out-Null
                $dialog.DialogResult = $false
                $dialog.Close()
                return
            }

            if ($result.Status -eq 'Saved') {
                $dialog.DialogResult = $true
                $dialog.Close()
            }
        } catch {
            [System.Windows.MessageBox]::Show(
                $_.Exception.Message,
                'Manual entry failed',
                'OK',
                'Warning'
            ) | Out-Null
        }
    }.GetNewClosure())

    Enter-JatGuiModalScope
    try {
        $null = $dialog.ShowDialog()
    } finally {
        Exit-JatGuiModalScope
    }
}


function Show-JatEditApplicationDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Owner,
        [Parameter(Mandatory)][object]$Application,
        [Parameter(Mandatory)][scriptblock]$OnSave
    )

    $dialog = New-JatDialog -DialogType 'EditApplication'
    $dialog.Owner = $Owner
    $dialog.FindName('EditJobTitle').Text = [string]$Application.JobTitle
    $dialog.FindName('EditCompany').Text = [string]$Application.Company
    $dialog.FindName('EditLocation').Text = [string]$Application.Location
    $dialog.FindName('EditReference').Text = [string]$Application.Reference
    $dialog.FindName('EditPublishedDate').Text = [string]$Application.PublishedDateDisplay
    $dialog.FindName('EditSource').Text = [string]$Application.Source
    $dialog.FindName('EditHtmlPath').Text = [string]$Application.HtmlFilePath

    $candidateDate = [datetime]::Today
    if (-not [string]::IsNullOrWhiteSpace([string]$Application.CandidateDate)) {
        $parsedDate = [datetime]::MinValue
        if ([datetime]::TryParse([string]$Application.CandidateDate, [ref]$parsedDate)) {
            $candidateDate = $parsedDate.Date
        }
    }
    $dialog.FindName('EditCandidateDate').SelectedDate = $candidateDate

    $dialog.FindName('EditCancelButton').Add_Click({
        $dialog.DialogResult = $false
        $dialog.Close()
    }.GetNewClosure())

    $dialog.FindName('EditSaveButton').Add_Click({
        try {
            $datePicker = $dialog.FindName('EditCandidateDate')
            $formData = [PSCustomObject]@{
                Id = [int]$Application.Id
                Company = $dialog.FindName('EditCompany').Text.Trim()
                JobTitle = $dialog.FindName('EditJobTitle').Text.Trim()
                Location = $dialog.FindName('EditLocation').Text.Trim()
                Reference = $dialog.FindName('EditReference').Text.Trim()
                PublishedDate = $dialog.FindName('EditPublishedDate').Text.Trim()
                CandidateDate = if ($datePicker.SelectedDate) {
                    ([datetime]$datePicker.SelectedDate).ToString('yyyy-MM-dd', [Globalization.CultureInfo]::InvariantCulture)
                } else { '' }
                Source = $dialog.FindName('EditSource').Text.Trim()
                AllowPotentialDuplicate = $false
            }
            $result = & $OnSave $formData
            if ($result.Status -eq 'RequiresConfirmation') {
                $answer = [System.Windows.MessageBox]::Show(
                    [string]$result.Message,
                    'Possible duplicate',
                    'YesNo',
                    'Warning'
                )
                if ($answer -ne [System.Windows.MessageBoxResult]::Yes) { return }
                $formData.AllowPotentialDuplicate = $true
                $result = & $OnSave $formData
            }
            if ($result.Status -eq 'Duplicate') {
                [System.Windows.MessageBox]::Show(
                    [string]$result.Message,
                    'Duplicate application',
                    'OK',
                    'Warning'
                ) | Out-Null
                return
            }
            if ($result.Status -eq 'Saved') {
                $dialog.DialogResult = $true
                $dialog.Close()
            }
        } catch {
            [System.Windows.MessageBox]::Show(
                $_.Exception.Message,
                'Update failed',
                'OK',
                'Warning'
            ) | Out-Null
        }
    }.GetNewClosure())

    Enter-JatGuiModalScope
    try {
        $null = $dialog.ShowDialog()
    } finally {
        Exit-JatGuiModalScope
    }
}


function Open-JatArchivedHtml {
    [CmdletBinding()]
    param(
        [Parameter()][AllowNull()][string]$Path,
        [Parameter()][string]$SourceLabel = 'source'
    )

    if ([string]::IsNullOrWhiteSpace($Path) -or -not (Test-Path -LiteralPath $Path -PathType Leaf)) {
        [System.Windows.MessageBox]::Show(
            "No archived HTML capture is available for $SourceLabel.",
            'Saved posting unavailable',
            'OK',
            'Information'
        ) | Out-Null
        return
    }

    try {
        Start-Process -FilePath $Path -ErrorAction Stop
    } catch {
        [System.Windows.MessageBox]::Show(
            "Unable to open the archived HTML file:`n$Path`n`n$($_.Exception.Message)",
            'Unable to open posting',
            'OK',
            'Warning'
        ) | Out-Null
    }
}


function Show-JatLinkedInAssociationConfirmation {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Owner,
        [Parameter()][string]$ExistingCompany,
        [Parameter()][string]$ExistingTitle,
        [Parameter()][string]$ExistingId,
        [Parameter()][string]$ExistingLocation,
        [Parameter()][string]$LinkedInCompany,
        [Parameter()][string]$LinkedInTitle,
        [Parameter()][string]$LinkedInLocation,
        [Parameter()][string]$ExternalSourceName,
        [Parameter()][string]$ExternalSourceUrl,
        [Parameter()][string]$LocationCoherence,
        [Parameter()][string]$EvidenceDescription
    )

    $associationXaml = @'
<Window xmlns="http://schemas.microsoft.com/winfx/2006/xaml/presentation"
        xmlns:x="http://schemas.microsoft.com/winfx/2006/xaml"
        Title="Confirm LinkedIn association"
        Width="570"
        SizeToContent="Height"
        MinHeight="400"
        WindowStartupLocation="CenterOwner"
        ResizeMode="NoResize"
        Background="#F8FAFC">

    <Grid Margin="18">
        <Grid.RowDefinitions>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
            <RowDefinition Height="Auto"/>
        </Grid.RowDefinitions>

        <StackPanel Grid.Row="0">
            <TextBlock Text="LinkedIn association"
                       FontSize="19"
                       FontWeight="Bold"
                       Margin="0,0,0,12"/>

            <TextBlock Text="A LinkedIn publication appears to describe the same job announcement as an existing external application."
                       TextWrapping="Wrap"
                       Margin="0,0,0,14"/>
        </StackPanel>

        <Border Grid.Row="1"
                BorderBrush="#D0D5DD"
                BorderThickness="1"
                CornerRadius="5"
                Padding="12"
                Margin="0,0,0,12"
                Background="White">

            <StackPanel>
                <TextBlock Text="EXISTING APPLICATION"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="ExistingCompany" TextWrapping="Wrap"/>
                <TextBlock x:Name="ExistingTitle" TextWrapping="Wrap"/>
                <TextBlock x:Name="ExistingId"/>
                <TextBlock x:Name="ExistingLocation"
                           TextWrapping="Wrap"
                           Margin="0,0,0,8"/>

                <Separator Margin="0,4,0,8"/>

                <TextBlock Text="LINKEDIN PUBLICATION"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="LinkedInCompany" TextWrapping="Wrap"/>
                <TextBlock x:Name="LinkedInTitle" TextWrapping="Wrap"/>
                <TextBlock x:Name="LinkedInLocation"
                           TextWrapping="Wrap"/>

                <Separator Margin="0,8,0,8"/>

                <TextBlock Text="EXTERNAL SOURCE"
                           FontWeight="Bold"
                           Foreground="#344054"
                           Margin="0,0,0,6"/>

                <TextBlock x:Name="ExternalSourceName"
                           TextWrapping="Wrap"/>

                <TextBlock x:Name="ExternalSourceUrl"
                           TextWrapping="Wrap"
                           Foreground="#1570EF"/>
            </StackPanel>
        </Border>

        <Border Grid.Row="2"
                x:Name="LocationWarningBorder"
                BorderThickness="1"
                CornerRadius="5"
                Padding="12"
                Margin="0,0,0,12"
                Background="#FFF7ED"
                BorderBrush="#F59E0B">

            <StackPanel>
                <TextBlock x:Name="LocationWarningTitle"
                           FontSize="15"
                           FontWeight="Bold"
                           Foreground="#B45309"
                           TextWrapping="Wrap"/>

                <TextBlock x:Name="LocationWarningDetails"
                           Foreground="#92400E"
                           TextWrapping="Wrap"
                           Margin="0,6,0,0"/>
            </StackPanel>
        </Border>

        <StackPanel Grid.Row="3">
            <TextBlock x:Name="AssociationDetails"
                       TextWrapping="Wrap"
                       Margin="0,0,0,14"/>

            <StackPanel Orientation="Horizontal"
                        HorizontalAlignment="Right">
                <Button x:Name="NoButton"
                        Content="No"
                        Width="100"
                        Height="32"
                        Margin="0,0,8,0"
                        IsCancel="True"/>

                <Button x:Name="YesButton"
                        Content="Yes"
                        Width="120"
                        Height="32"
                        IsDefault="True"
                        Background="#1570EF"
                        Foreground="White"
                        BorderThickness="0"/>
            </StackPanel>
        </StackPanel>
    </Grid>
</Window>
'@

    $associationReader = New-Object System.Xml.XmlNodeReader ([xml]$associationXaml)
    $associationDialog = [Windows.Markup.XamlReader]::Load($associationReader)
    $associationDialog.Owner = $Owner
    $associationDialog.FontSize = 14

    $associationDialog.FindName('ExistingCompany').Text = "Company: $ExistingCompany"
    $associationDialog.FindName('ExistingTitle').Text = "Job title: $ExistingTitle"
    $associationDialog.FindName('ExistingId').Text = "Application ID: $ExistingId"
    $associationDialog.FindName('ExistingLocation').Text = "Location: $ExistingLocation"
    $associationDialog.FindName('LinkedInCompany').Text = "Company: $LinkedInCompany"
    $associationDialog.FindName('LinkedInTitle').Text = "Job title: $LinkedInTitle"
    $associationDialog.FindName('LinkedInLocation').Text = "Location: $LinkedInLocation"

    if (-not [string]::IsNullOrWhiteSpace($ExternalSourceName)) {
        $associationDialog.FindName('ExternalSourceName').Text = "Source: $ExternalSourceName"
        $associationDialog.FindName('ExternalSourceUrl').Text = $ExternalSourceUrl
    } else {
        $associationDialog.FindName('ExternalSourceName').Text = 'Source: Not available'
        $associationDialog.FindName('ExternalSourceUrl').Text = ''
    }

    $warningTitle = $associationDialog.FindName('LocationWarningTitle')
    $warningDetails = $associationDialog.FindName('LocationWarningDetails')
    $warningBorder = $associationDialog.FindName('LocationWarningBorder')

    if ($LocationCoherence -eq 'Different locations') {
        $associationDialog.Background = [System.Windows.Media.BrushConverter]::new().ConvertFromString('#FFF7ED')
        $warningTitle.Text = "⚠ WARNING: DIFFERENT LOCATIONS"
        $warningDetails.Text = "The existing application and the LinkedIn publication indicate different cities. Check carefully before associating them."
        $warningDetails.FontSize = 14
        $warningDetails.FontWeight = [System.Windows.FontWeights]::SemiBold
    } elseif ($LocationCoherence -eq 'Consistent') {
        $warningTitle.Text = "✓ LOCATIONS MATCH"
        $warningTitle.Foreground = [System.Windows.Media.Brushes]::DarkGreen
        $warningDetails.Text = "Both publications indicate the same city."
        $warningBorder.Background = [System.Windows.Media.Brushes]::Honeydew
        $warningBorder.BorderBrush = [System.Windows.Media.Brushes]::ForestGreen
    } else {
        $warningTitle.Text = "⚠ LOCATION COULD NOT BE VERIFIED"
        $warningDetails.Text = "At least one publication does not provide a usable location. Please check manually."
    }

    $associationDialog.FindName('AssociationDetails').Text = @"
$EvidenceDescription

If you accept:
- The existing application will be retained.
- Empty Company, Location and LinkedInUrl fields will be completed.
- The LinkedIn evidence will be linked to the existing application.
- Both HTML archives will be preserved.
- No second application will be created.

If you decline, the LinkedIn evidence will remain pending and separate.
"@

    $associationDialog.FindName('YesButton').Add_Click({
        $associationDialog.DialogResult = $true
    }.GetNewClosure())
    $associationDialog.FindName('NoButton').Add_Click({
        $associationDialog.DialogResult = $false
    }.GetNewClosure())

    Enter-JatGuiModalScope
    try {
        return [bool]$associationDialog.ShowDialog()
    } finally {
        Exit-JatGuiModalScope
    }
}


function Set-JatImportPreview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$PreviewControl,
        [Parameter()][AllowNull()][object]$Data,
        [Parameter()][string]$Placeholder = 'No extraction available yet.'
    )

    if (-not $Data) {
        $PreviewControl.Text = $Placeholder
        return
    }

    $PreviewControl.Text = @(
        "Company: $($Data.Company)",
        "Job title: $($Data.JobTitle)",
        "Location: $($Data.Location)",
        "Reference: $($Data.Reference)",
        "Published date: $($Data.PublishedDate)",
        "Source: $($Data.Source)",
        "LinkedInUrl: $($Data.LinkedInUrl)",
        "ApplyUrl: $($Data.ApplyUrl)",
        "PartnerUrl: $($Data.PartnerUrl)",
        "PartnerUrlKey: $($Data.PartnerUrlKey)",
        "Partner host: $($Data.PartnerHost)",
        "Extraction warning: $($Data.ExtractionWarning)"
    ) -join [Environment]::NewLine
}


function Connect-JatImportFetchButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button]$Button,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$UrlControl,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$PreviewControl,
        [Parameter(Mandatory)][scriptblock]$OnAnalyzeUrl
    )

    $buttonHandler = {
        try {
            $candidateUrl = $UrlControl.Text.Trim()
            $job = & $OnAnalyzeUrl $candidateUrl
            Set-JatImportPreview -PreviewControl $PreviewControl -Data $job
            [System.Windows.MessageBox]::Show(
                'The page was analyzed. Check the extraction preview, then click Import and save.',
                'Analysis complete',
                'OK',
                'Information'
            ) | Out-Null
        } catch {
            [System.Windows.MessageBox]::Show(
                "Could not retrieve the page automatically.`n$($_.Exception.Message)`n`nTry Paste text or Import saved page.",
                'URL import',
                'OK',
                'Warning'
            ) | Out-Null
        }
    }.GetNewClosure()

    $Button.Add_Click($buttonHandler)
}

function Connect-JatImportTextPreview {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$TextControl,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$UrlControl,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$PreviewControl,
        [Parameter(Mandatory)][scriptblock]$OnBuildPreview
    )

    $refresh = {
        $previewData = & $OnBuildPreview $TextControl.Text $UrlControl.Text
        if ($null -eq $previewData) {
            Set-JatImportPreview -PreviewControl $PreviewControl -Data $null -Placeholder 'Paste the job posting text to display a basic extraction preview.'
        } else {
            Set-JatImportPreview -PreviewControl $PreviewControl -Data $previewData
        }
    }.GetNewClosure()

    $TextControl.Add_TextChanged($refresh)
    $UrlControl.Add_TextChanged($refresh)
}

function Connect-JatImportBrowseButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button]$Button,
        [Parameter(Mandatory)][System.Windows.Window]$Owner,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$FileControl,
        [Parameter()][string]$InitialDirectory,
        [Parameter(Mandatory)][scriptblock]$OnFileSelected
    )

    $handler = {
        $picker = New-Object Microsoft.Win32.OpenFileDialog
        $picker.Title = 'Select a captured HTML page (scanned from the capture folder)'
        $picker.Filter = 'Saved web pages (*.html;*.htm;*.txt)|*.html;*.htm;*.txt|HTML pages (*.html;*.htm)|*.html;*.htm|All files (*.*)|*.*'
        if (-not [string]::IsNullOrWhiteSpace($InitialDirectory) -and (Test-Path -LiteralPath $InitialDirectory -PathType Container)) {
            $picker.InitialDirectory = $InitialDirectory
        }
        if ($picker.ShowDialog($Owner)) {
            $FileControl.Text = $picker.FileName
            & $OnFileSelected $picker.FileName
        }
    }.GetNewClosure()

    $Button.Add_Click($handler)
}


function Connect-JatDialogCancelButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button]$Button,
        [Parameter(Mandatory)][System.Windows.Window]$Window
    )

    $handler = {
        $Window.DialogResult = $false
        $Window.Close()
    }.GetNewClosure()
    $Button.Add_Click($handler)
}


function Close-JatDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Window,
        [Parameter()][AllowNull()][object]$DialogResult
    )

    if ($null -ne $DialogResult) {
        $Window.DialogResult = [bool]$DialogResult
    }
    $Window.Close()
}

function Get-JatImportDialogControls {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Window]$Window)

    $names = @{
        Tabs = 'ImportTabs'
        UrlBox = 'UrlBox'
        PasteBox = 'PasteBox'
        PasteUrlBox = 'PasteUrlBox'
        FileBox = 'FileBox'
        FileUrlBox = 'FileUrlBox'
        FetchButton = 'FetchButton'
        BrowseButton = 'BrowseButton'
        SavedFolderText = 'SavedFolderText'
        PreviewBox = 'PreviewBox'
        SaveButton = 'SaveButton'
        CancelButton = 'CancelButton'
    }

    $controls = @{}
    foreach ($key in $names.Keys) {
        $control = $Window.FindName($names[$key])
        if ($null -eq $control) {
            throw "Interface.GUI: import dialog control '$($names[$key])' was not found."
        }
        $controls[$key] = $control
    }

    return [PSCustomObject]$controls
}

function Connect-JatImportSaveButton {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Controls.Button]$Button,
        [Parameter(Mandatory)][System.Windows.Controls.TabControl]$Tabs,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$PasteBox,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$PasteUrlBox,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$FileBox,
        [Parameter(Mandatory)][System.Windows.Controls.TextBox]$FileUrlBox,
        [Parameter(Mandatory)][scriptblock]$OnSave
    )

    $handler = {
        $formData = [PSCustomObject]@{
            SelectedTabIndex = [int]$Tabs.SelectedIndex
            PasteText = [string]$PasteBox.Text
            PasteUrl = [string]$PasteUrlBox.Text
            FilePath = [string]$FileBox.Text
            FileUrl = [string]$FileUrlBox.Text
        }
        & $OnSave $formData
    }.GetNewClosure()
    $Button.Add_Click($handler)
}


function Show-JatImportDialog {
    [CmdletBinding()]
    param(
        [Parameter()][AllowNull()][System.Windows.Window]$Owner,
        [Parameter()][AllowEmptyString()][string]$SavedFolderSummary = '',
        [Parameter()][switch]$SavedPageMode,
        [Parameter()][AllowEmptyString()][string]$FilePath = '',
        [Parameter()][string]$PreviewPlaceholder = 'Analyze a URL or select a saved HTML page to display the extracted information here.',
        [Parameter(Mandatory)][scriptblock]$OnBuildTextPreview,
        [Parameter(Mandatory)][scriptblock]$OnAnalyzeUrl,
        [Parameter(Mandatory)][scriptblock]$OnFileSelected,
        [Parameter(Mandatory)][scriptblock]$OnSave,
        [Parameter()][scriptblock]$OnOpening,
        [Parameter()][scriptblock]$OnClosed,
        [Parameter()][string]$InitialDirectory = ''
    )

    $window = New-JatDialog -DialogType 'Import' -Owner $Owner
    $controls = Get-JatImportDialogControls -Window $window

    $controls.SavedFolderText.Text = $SavedFolderSummary
    if ($SavedPageMode) {
        $controls.Tabs.SelectedIndex = 2
    }

    Set-JatImportPreview -PreviewControl $controls.PreviewBox -Data $null -Placeholder $PreviewPlaceholder

    $renderFilePreview = {
        param($SelectedPath)
        try {
            $previewData = & $OnFileSelected $SelectedPath $controls.FileUrlBox.Text
            Set-JatImportPreview -PreviewControl $controls.PreviewBox -Data $previewData
        }
        catch {
            Set-JatImportPreview -PreviewControl $controls.PreviewBox -Data $null -Placeholder "Preview unavailable: $($_.Exception.Message)"
        }
    }.GetNewClosure()

    if (-not [string]::IsNullOrWhiteSpace($FilePath)) {
        if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf)) {
            throw "The captured HTML file does not exist: $FilePath"
        }
        if ([System.IO.Path]::GetExtension($FilePath).ToLowerInvariant() -notin @('.html', '.htm')) {
            throw 'The Chrome capture request must point to an .htm or .html file.'
        }

        $controls.Tabs.SelectedIndex = 2
        $controls.FileBox.Text = $FilePath
        & $renderFilePreview $FilePath
    }

    Connect-JatImportTextPreview -TextControl $controls.PasteBox -UrlControl $controls.PasteUrlBox -PreviewControl $controls.PreviewBox -OnBuildPreview $OnBuildTextPreview
    Connect-JatImportFetchButton -Button $controls.FetchButton -UrlControl $controls.UrlBox -PreviewControl $controls.PreviewBox -OnAnalyzeUrl $OnAnalyzeUrl
    Connect-JatImportBrowseButton -Button $controls.BrowseButton -Owner $window -FileControl $controls.FileBox -InitialDirectory $InitialDirectory -OnFileSelected $renderFilePreview
    Connect-JatDialogCancelButton -Button $controls.CancelButton -Window $window

    $saveCallback = {
        param($FormData)
        $FormData | Add-Member -MemberType NoteProperty -Name Window -Value $window -Force
        & $OnSave $FormData
    }.GetNewClosure()
    Connect-JatImportSaveButton -Button $controls.SaveButton -Tabs $controls.Tabs -PasteBox $controls.PasteBox -PasteUrlBox $controls.PasteUrlBox -FileBox $controls.FileBox -FileUrlBox $controls.FileUrlBox -OnSave $saveCallback

    return Show-JatModalDialog -Window $window -OnOpening $OnOpening -OnClosed $OnClosed
}

function Show-JatModalDialog {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Window,
        [Parameter()][scriptblock]$OnOpening,
        [Parameter()][scriptblock]$OnClosed
    )

    Enter-JatGuiModalScope
    try {
        if ($OnOpening -is [scriptblock]) { & $OnOpening }
        return $Window.ShowDialog()
    } finally {
        try {
            if ($OnClosed -is [scriptblock]) { & $OnClosed }
        } finally {
            Exit-JatGuiModalScope
        }
    }
}


function Show-JatMainWindow {
    [CmdletBinding()]
    param([Parameter(Mandatory)][System.Windows.Window]$Window)
    return $Window.ShowDialog()
}


function Show-JatMessageBox {
    [CmdletBinding()]
    param([Parameter(Mandatory)][object[]]$Arguments)

    switch ($Arguments.Count) {
        1 { return [System.Windows.MessageBox]::Show([string]$Arguments[0]) }
        2 { return [System.Windows.MessageBox]::Show([string]$Arguments[0], [string]$Arguments[1]) }
        3 {
            $buttons = [System.Windows.MessageBoxButton][Enum]::Parse([System.Windows.MessageBoxButton], [string]$Arguments[2])
            return [System.Windows.MessageBox]::Show([string]$Arguments[0], [string]$Arguments[1], $buttons)
        }
        4 {
            $buttons = [System.Windows.MessageBoxButton][Enum]::Parse([System.Windows.MessageBoxButton], [string]$Arguments[2])
            $icon = [System.Windows.MessageBoxImage][Enum]::Parse([System.Windows.MessageBoxImage], [string]$Arguments[3])
            return [System.Windows.MessageBox]::Show([string]$Arguments[0], [string]$Arguments[1], $buttons, $icon)
        }
        5 {
            $buttons = [System.Windows.MessageBoxButton][Enum]::Parse([System.Windows.MessageBoxButton], [string]$Arguments[2])
            $icon = [System.Windows.MessageBoxImage][Enum]::Parse([System.Windows.MessageBoxImage], [string]$Arguments[3])
            $default = [System.Windows.MessageBoxResult][Enum]::Parse([System.Windows.MessageBoxResult], [string]$Arguments[4])
            return [System.Windows.MessageBox]::Show([string]$Arguments[0], [string]$Arguments[1], $buttons, $icon, $default)
        }
        default { throw "Unsupported MessageBox argument count: $($Arguments.Count)." }
    }
}


function Start-JatChromeRequestPump {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)][System.Windows.Window]$Window,
        [Parameter(Mandatory)][scriptblock]$ReceiveRequest,
        [Parameter(Mandatory)][scriptblock]$CanProcess,
        [Parameter(Mandatory)][scriptblock]$OnCapture,
        [Parameter()][int]$IntervalMilliseconds = 300
    )

    $timer = New-Object Windows.Threading.DispatcherTimer
    $timer.Interval = [TimeSpan]::FromMilliseconds($IntervalMilliseconds)
    $tickHandler = {
        if ($script:JatGuiModalDepth -gt 0) { return }
        if (-not (& $CanProcess)) { return }

        $message = & $ReceiveRequest
        if ($null -eq $message) { return }

        try {
            if ($message -is [string]) {
                $request = ConvertFrom-Json -InputObject $message -ErrorAction Stop
            } else {
                $request = $message
            }

            switch ([string]$request.action) {
                'activate' {
                    if ($Window.WindowState -eq [Windows.WindowState]::Minimized) {
                        $Window.WindowState = [Windows.WindowState]::Normal
                    }
                    $Window.Activate()
                }
                'capture' {
                    & $OnCapture $request
                }
                default {
                    throw 'Unknown local IPC request.'
                }
            }
        } catch {
            Show-JatMessageBox -Arguments @(
                $_.Exception.Message,
                'Chrome capture request',
                'OK',
                'Warning'
            ) | Out-Null
        }
    }.GetNewClosure()

    $timer.Add_Tick($tickHandler)
    $timer.Start()
    return $timer
}

function Stop-JatChromeRequestPump {
    [CmdletBinding()]
    param([Parameter()][AllowNull()][object]$Timer)
    if ($null -ne $Timer) {
        try { $Timer.Stop() } catch { }
    }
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

    $createDialogCommand = Get-Command -Name 'New-JatDialog' -CommandType Function -ErrorAction Stop
    $createDialog = {
        param([string]$DialogType, $Owner)
        & $createDialogCommand -DialogType $DialogType -Owner $Owner
    }.GetNewClosure()
    $closeDialogCommand = Get-Command -Name 'Close-JatDialog' -CommandType Function -ErrorAction Stop
    $closeDialog = {
        param($Window, $DialogResult)
        & $closeDialogCommand -Window $Window -DialogResult $DialogResult
    }.GetNewClosure()

    $connectMainWindowCommand = Get-Command -Name 'Connect-JatMainWindow' -CommandType Function -ErrorAction Stop
    $showStatusDialogCommand = Get-Command -Name 'Show-JatStatusDialog' -CommandType Function -ErrorAction Stop
    $showManualEntryDialogCommand = Get-Command -Name 'Show-JatManualEntryDialog' -CommandType Function -ErrorAction Stop
    $showEditApplicationDialogCommand = Get-Command -Name 'Show-JatEditApplicationDialog' -CommandType Function -ErrorAction Stop
    $openArchivedHtmlCommand = Get-Command -Name 'Open-JatArchivedHtml' -CommandType Function -ErrorAction Stop
    $showLinkedInAssociationCommand = Get-Command -Name 'Show-JatLinkedInAssociationConfirmation' -CommandType Function -ErrorAction Stop
    $showImportDialogCommand = Get-Command -Name 'Show-JatImportDialog' -CommandType Function -ErrorAction Stop
    $setImportPreviewCommand = Get-Command -Name 'Set-JatImportPreview' -CommandType Function -ErrorAction Stop
    $connectImportFetchCommand = Get-Command -Name 'Connect-JatImportFetchButton' -CommandType Function -ErrorAction Stop
    $connectImportTextCommand = Get-Command -Name 'Connect-JatImportTextPreview' -CommandType Function -ErrorAction Stop
    $connectImportBrowseCommand = Get-Command -Name 'Connect-JatImportBrowseButton' -CommandType Function -ErrorAction Stop
    $connectCancelButtonCommand = Get-Command -Name 'Connect-JatDialogCancelButton' -CommandType Function -ErrorAction Stop
    $connectImportSaveCommand = Get-Command -Name 'Connect-JatImportSaveButton' -CommandType Function -ErrorAction Stop
    $showModalDialogCommand = Get-Command -Name 'Show-JatModalDialog' -CommandType Function -ErrorAction Stop
    $showMainWindowCommand = Get-Command -Name 'Show-JatMainWindow' -CommandType Function -ErrorAction Stop
    $showMessageBoxCommand = Get-Command -Name 'Show-JatMessageBox' -CommandType Function -ErrorAction Stop
    $startChromePumpCommand = Get-Command -Name 'Start-JatChromeRequestPump' -CommandType Function -ErrorAction Stop
    $stopChromePumpCommand = Get-Command -Name 'Stop-JatChromeRequestPump' -CommandType Function -ErrorAction Stop
    $connectMainWindow = {
        param([System.Windows.Window]$Window, [hashtable]$Handlers)
        & $connectMainWindowCommand -Window $Window -Handlers $Handlers
    }.GetNewClosure()

    $showStatusDialog = {
        param([System.Windows.Window]$Owner, [object]$Application, [scriptblock]$OnSave)
        & $showStatusDialogCommand -Owner $Owner -Application $Application -OnSave $OnSave
    }.GetNewClosure()

    $showManualEntryDialog = {
        param([System.Windows.Window]$Owner, [string]$SavedPagesPath, [scriptblock]$OnSave)
        & $showManualEntryDialogCommand -Owner $Owner -SavedPagesPath $SavedPagesPath -OnSave $OnSave
    }.GetNewClosure()

    $showEditApplicationDialog = {
        param([System.Windows.Window]$Owner, [object]$Application, [scriptblock]$OnSave)
        & $showEditApplicationDialogCommand -Owner $Owner -Application $Application -OnSave $OnSave
    }.GetNewClosure()

    $openArchivedHtml = {
        param([AllowNull()][string]$Path, [string]$SourceLabel = 'source')
        & $openArchivedHtmlCommand -Path $Path -SourceLabel $SourceLabel
    }.GetNewClosure()

    $showLinkedInAssociation = {
        param([hashtable]$Parameters)
        & $showLinkedInAssociationCommand @Parameters
    }.GetNewClosure()
    $showImportDialog = {
        param([hashtable]$Parameters)
        & $showImportDialogCommand @Parameters
    }.GetNewClosure()

    $setImportPreview = {
        param([System.Windows.Controls.TextBox]$PreviewControl, [AllowNull()][object]$Data, [string]$Placeholder = 'No extraction available yet.')
        & $setImportPreviewCommand -PreviewControl $PreviewControl -Data $Data -Placeholder $Placeholder
    }.GetNewClosure()

    $connectImportFetch = {
        param($Button, $UrlControl, $PreviewControl, $OnAnalyzeUrl)
        & $connectImportFetchCommand -Button $Button -UrlControl $UrlControl -PreviewControl $PreviewControl -OnAnalyzeUrl $OnAnalyzeUrl
    }.GetNewClosure()
    $connectImportText = {
        param($TextControl, $UrlControl, $PreviewControl, $OnBuildPreview)
        & $connectImportTextCommand -TextControl $TextControl -UrlControl $UrlControl -PreviewControl $PreviewControl -OnBuildPreview $OnBuildPreview
    }.GetNewClosure()
    $connectImportBrowse = {
        param($Button, $Owner, $FileControl, $InitialDirectory, $OnFileSelected)
        & $connectImportBrowseCommand -Button $Button -Owner $Owner -FileControl $FileControl -InitialDirectory $InitialDirectory -OnFileSelected $OnFileSelected
    }.GetNewClosure()
    $connectCancelButton = {
        param($Button, $Window)
        & $connectCancelButtonCommand -Button $Button -Window $Window
    }.GetNewClosure()
    $connectImportSave = {
        param($Button, $Tabs, $PasteBox, $PasteUrlBox, $FileBox, $FileUrlBox, $OnSave)
        & $connectImportSaveCommand -Button $Button -Tabs $Tabs -PasteBox $PasteBox -PasteUrlBox $PasteUrlBox -FileBox $FileBox -FileUrlBox $FileUrlBox -OnSave $OnSave
    }.GetNewClosure()
    $getImportDialogControls = {
        param($Window)
        Get-JatImportDialogControls -Window $Window
    }.GetNewClosure()
    $showModalDialog = {
        param($Window, $OnOpening, $OnClosed)
        & $showModalDialogCommand -Window $Window -OnOpening $OnOpening -OnClosed $OnClosed
    }.GetNewClosure()
    $showMainWindow = {
        param($Window)
        & $showMainWindowCommand -Window $Window
    }.GetNewClosure()
    $showMessageBox = {
        param([object[]]$Arguments)
        & $showMessageBoxCommand -Arguments $Arguments
    }.GetNewClosure()
    $startChromePump = {
        param($Window, $ReceiveRequest, $CanProcess, $OnCapture, [int]$IntervalMilliseconds = 300)
        & $startChromePumpCommand -Window $Window -ReceiveRequest $ReceiveRequest -CanProcess $CanProcess -OnCapture $OnCapture -IntervalMilliseconds $IntervalMilliseconds
    }.GetNewClosure()
    $stopChromePump = {
        param($Timer)
        & $stopChromePumpCommand -Timer $Timer
    }.GetNewClosure()

    $guiContext = @{
        ReceiveChromeRequest = $receiveChromeRequest
        GetPendingChromeCapturePaths = $Context['GetPendingChromeCapturePaths']
        StopChromeReception = $Context['StopChromeReception']
        SubmitEngineRequest = $submitEngineRequest
        CreateMainWindow = $createMainWindow
        CreateDialog = $createDialog
        GetImportDialogControls = $getImportDialogControls
        CloseDialog = $closeDialog
        ConnectMainWindow = $connectMainWindow
        ShowStatusDialog = $showStatusDialog
        ShowManualEntryDialog = $showManualEntryDialog
        ShowEditApplicationDialog = $showEditApplicationDialog
        OpenArchivedHtml = $openArchivedHtml
        ShowLinkedInAssociationConfirmation = $showLinkedInAssociation
        ShowImportDialog = $showImportDialog
        SetImportPreview = $setImportPreview
        ConnectImportFetch = $connectImportFetch
        ConnectImportTextPreview = $connectImportText
        ConnectImportBrowse = $connectImportBrowse
        ConnectCancelButton = $connectCancelButton
        ConnectImportSave = $connectImportSave
        ShowModalDialog = $showModalDialog
        ShowMainWindow = $showMainWindow
        ShowMessageBox = $showMessageBox
        StartChromeRequestPump = $startChromePump
        StopChromeRequestPump = $stopChromePump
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

    $refreshRows = {
        param([object[]]$Rows)
        $safeRows = @($Rows)
        $grid.ItemsSource = $null
        $grid.ItemsSource = $safeRows
        $controls['TotalText'].Text = [string]$safeRows.Count
        $controls['ActiveText'].Text = [string](@($safeRows | Where-Object { $_.Status -in @('Applied','Awaiting response','Interview') }).Count)
        $controls['InterviewText'].Text = [string](@($safeRows | Where-Object { $_.Status -eq 'Interview' }).Count)
        $controls['RejectedText'].Text = [string](@($safeRows | Where-Object { $_.Status -eq 'Rejected' }).Count)
    }.GetNewClosure()

    $setEnvironment = {
        param([ValidateSet('PRODUCTION','TEST')][string]$Environment)
        $badge = $Window.FindName('EnvironmentBadge')
        $badgeText = $Window.FindName('EnvironmentBadgeText')
        $badgeText.FontSize = 18
        $switchButton = $controls['SwitchDatabaseButton']
        $deleteTestButton = $controls['DeleteSelectedTestButton']
        $header = $Window.FindName('HeaderBorder')
        $root = $Window.FindName('RootDockPanel')
        $contentGrid = $Window.FindName('MainContentGrid')
        $converter = [Windows.Media.BrushConverter]::new()

        if ($Environment -eq 'TEST') {
            $deleteTestButton.Visibility = [System.Windows.Visibility]::Visible
            $Window.Title = '[HOMOL] Job Application Tracker'
            $background = $converter.ConvertFromString('#FFF1E4')
            $Window.Background = $background
            $root.Background = $background
            $contentGrid.Background = $background
            $header.Background = $converter.ConvertFromString('#A84300')
            $badgeText.Text = 'HOMOL'
            $badge.Background = $converter.ConvertFromString('#FFD08A')
            $badgeText.Foreground = $converter.ConvertFromString('#542000')
            $switchButton.Content = 'Goback PROD'
            $switchButton.Background = $converter.ConvertFromString('#FFE0B8')
            $switchButton.Foreground = $converter.ConvertFromString('#542000')
        } else {
            $deleteTestButton.Visibility = [System.Windows.Visibility]::Collapsed
            $Window.Title = 'Job Application Tracker'
            $background = $converter.ConvertFromString('#F3F5F8')
            $Window.Background = $background
            $root.Background = $background
            $contentGrid.Background = $background
            $header.Background = $converter.ConvertFromString('#202B3C')
            $badgeText.Text = 'PROD'
            $badge.Background = $converter.ConvertFromString('#D7F5E5')
            $badgeText.Foreground = $converter.ConvertFromString('#14532D')
            $switchButton.Content = 'Switch HOMOL'
            $switchButton.Background = $converter.ConvertFromString('#FFFFFF')
            $switchButton.Foreground = $converter.ConvertFromString('#202B3C')
        }
    }.GetNewClosure()

    return [PSCustomObject]@{
        Grid = $grid
        RefreshRows = $refreshRows
        SetEnvironment = $setEnvironment
    }
}

Export-ModuleMember -Function @(
    'Start-JatService',
    'Stop-JatService',
    'Test-JatGuiServiceRunning',
    'New-JatMainWindow',
    'New-JatDialog',
    'Get-JatImportDialogControls',
    'Close-JatDialog',
    'Connect-JatMainWindow',
    'Show-JatStatusDialog',
    'Show-JatManualEntryDialog',
    'Show-JatEditApplicationDialog',
    'Open-JatArchivedHtml',
    'Show-JatLinkedInAssociationConfirmation',
    'Set-JatImportPreview',
    'Connect-JatImportFetchButton',
    'Connect-JatImportTextPreview',
    'Connect-JatImportBrowseButton',
    'Connect-JatDialogCancelButton',
    'Connect-JatImportSaveButton',
    'Show-JatImportDialog',
    'Show-JatModalDialog',
    'Show-JatMainWindow',
    'Show-JatMessageBox',
    'Start-JatChromeRequestPump',
    'Stop-JatChromeRequestPump'
)
