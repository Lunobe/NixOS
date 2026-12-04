$log = 'C:\ProgramData\Realtek\Audio\RtkConfig\lab.log'
function L($m) { Add-Content $log ("{0} [post-boot] {1}" -f (Get-Date -Format s), $m) }
L 'start'
$gpu = Get-PnpDevice | Where-Object { $_.InstanceId -like 'PCI\VEN_1002&DEV_164E*' }
if ($gpu) { pnputil /enable-device $gpu.InstanceId | Out-Null }
$err = $null
for ($i = 0; $i -lt 45; $i++) {
  $err = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -like 'AMD*' }).ConfigManagerErrorCode
  if ($err -eq 0) { break }
  Start-Sleep 2
}
if ($err -ne 0) { L "GPU not healthy, error code $err"; exit 1 }
L 'GPU ok'
$vdd = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -eq 'Virtual Display Driver' }).ConfigManagerErrorCode
if ($vdd -ne 0) {
  L "recreating virtual display (state $vdd)"
  Get-PnpDevice | Where-Object { $_.InstanceId -like 'ROOT\DISPLAY*' } | ForEach-Object { pnputil /remove-device $_.InstanceId | Out-Null }
  & 'C:\ProgramData\Realtek\Audio\RtkConfig\devcon.exe' install 'C:\ProgramData\Realtek\Audio\RtkConfig\vdd\MttVDD.inf' 'Root\MttVDD' | Out-Null
  for ($i = 0; $i -lt 15; $i++) {
    $vdd = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -eq 'Virtual Display Driver' }).ConfigManagerErrorCode
    if ($vdd -eq 0) { break }
    Start-Sleep 2
  }
  L "virtual display state $vdd"
}
Restart-Service SunshineService -Force -WarningAction SilentlyContinue
L 'sunshine restarted'

