. "$PSScriptRoot\common.ps1"
$report = @("Tool check $(Get-Date -Format s)")
foreach ($t in 'git','python','psql','pg_dump') {
    $path = Find-PgTool $t
    if ($path) { $report += "OK      $t : $((& $path --version 2>&1) -join ' ')" }
    else       { $report += "MISSING $t" }
}
$pbi = (Test-Path "C:\Program Files\Power BI Desktop\bin\PBIDesktop.exe") -or
       [bool](Get-AppxPackage -Name '*PowerBIDesktop*' -ErrorAction SilentlyContinue)
$report += "Power BI Desktop found: $pbi"
$report | Set-Content (Join-Path $Out '01_tools.txt') -Encoding UTF8
$report
