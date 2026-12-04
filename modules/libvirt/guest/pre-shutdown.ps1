$log = 'C:\ProgramData\Realtek\Audio\RtkConfig\lab.log'
function L($m) { Add-Content $log ("{0} [pre-shutdown] {1}" -f (Get-Date -Format s), $m) }
L 'start'
Stop-Service SunshineService -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
Get-PnpDevice | Where-Object { $_.FriendlyName -eq 'Virtual Display Driver' } | ForEach-Object { pnputil /disable-device $_.InstanceId | Out-Null; L "disabled $($_.InstanceId)" }
$gpu = Get-PnpDevice | Where-Object { $_.InstanceId -like 'PCI\VEN_1002&DEV_164E*' }
if ($gpu) { pnputil /disable-device $gpu.InstanceId | Out-Null; L 'disabled GPU' }
Start-Sleep 3
L 'done'

