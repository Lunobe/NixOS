#!/usr/bin/env bash
# Safe restart of malware-win11 with the passed-through iGPU.
#
# The iGPU cannot be reset by the host, so Windows must stop the GPU cleanly
# before the VM goes down (disable GPU + virtual display), and everything is
# brought back after boot. Without this, the next start ends in error 43 until
# the host is rebooted.
#
# usage: restart-win11.sh [--force] [--no-guest-prep] [--dry-run]
#   --force           virsh destroy if the guest does not shut down in time
#   --no-guest-prep   skip the guest-side steps (use only if SSH is down;
#                     the iGPU will probably need a host reboot afterwards)
#   --dry-run         print the steps, change nothing

set -u

VM=win11
GW=nixos-26.05
GUEST=beluno@10.100.102.7
GPU=${LAB_IGPU_PCI:-0000:0d:00.0}
VIRSH=(virsh -c qemu:///system)
SSH=(ssh -o BatchMode=yes -o ConnectTimeout=8 -o LogLevel=ERROR -p 2222 "$GUEST")

FORCE=0 PREP=1 DRY=0
for a in "$@"; do
  case $a in
    --force) FORCE=1 ;;
    --no-guest-prep) PREP=0 ;;
    --dry-run) DRY=1 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) echo "unknown option: $a" >&2; exit 64 ;;
  esac
done

log() { printf '\033[1m==> %s\033[0m\n' "$*"; }
warn() { printf '\033[33mwarning: %s\033[0m\n' "$*" >&2; }
die() { printf '\033[31merror: %s\033[0m\n' "$*" >&2; exit 1; }

# run a PowerShell script (stdin) in the guest via -EncodedCommand (the guest's
# PowerShell default shell drops multi-line stdin, so feed it base64 UTF-16LE)
guest() {
  local b64
  b64=$(python3 -c 'import sys,base64;print(base64.b64encode(sys.stdin.buffer.read().decode().encode("utf-16-le")).decode())')
  "${SSH[@]}" "powershell -NoProfile -EncodedCommand $b64" 2>&1 |
    grep -v -E 'post-quantum|store now|openssh.com/pq|server may need|^[[:space:]]*$'
  return "${PIPESTATUS[0]}"
}

wait_ssh() {
  local limit=$1 i
  for ((i = 0; i < limit; i += 5)); do
    "${SSH[@]}" 'echo up' >/dev/null 2>&1 && return 0
    sleep 5
  done
  return 1
}

vm_state() { "${VIRSH[@]}" domstate "$1" 2>/dev/null | head -1; }

if ((DRY)); then
  log "dry run: would do the following"
  cat <<EOF
  1. start $GW if it is not running
  2. guest: stop Sunshine, disable virtual display and the AMD GPU   (skipped: $((PREP ? 0 : 1)))
  3. virsh shutdown $VM (wait up to 120 s, --force => destroy)
  4. wait for the host hook "igpu-reset", check $GPU is on vfio-pci
  5. virsh start $VM, wait for SSH
  6. guest: enable GPU (must reach error code 0), recreate virtual display,
     restart Sunshine, wait for the AMD encoder
  7. check Sunshine through the gateway
EOF
  exit 0
fi

[[ $(vm_state "$VM") == running ]] || die "$VM is not running; start it with: virsh -c qemu:///system start $VM"

if [[ $(vm_state "$GW") != running ]]; then
  log "starting $GW"
  "${VIRSH[@]}" start "$GW" >/dev/null || die "cannot start $GW"
  sleep 25
fi

if ((PREP)); then
  log "guest: stopping Sunshine, disabling virtual display and GPU"
  wait_ssh 20 || die "guest is not reachable over SSH (use --no-guest-prep to skip, but expect a dirty iGPU)"
  guest <<'EOF' || die "guest preparation failed"
Stop-Service SunshineService -Force -ErrorAction SilentlyContinue -WarningAction SilentlyContinue
Get-PnpDevice | Where-Object { $_.FriendlyName -eq 'Virtual Display Driver' } | ForEach-Object { pnputil /disable-device $_.InstanceId | Out-Null }
$gpu = Get-PnpDevice | Where-Object { $_.InstanceId -like 'PCI\VEN_1002&DEV_164E*' }
if ($gpu) { pnputil /disable-device $gpu.InstanceId | Out-Null }
Start-Sleep 3
Get-CimInstance Win32_VideoController | ForEach-Object { "  $($_.Name): error $($_.ConfigManagerErrorCode)" }
EOF
else
  warn "skipping guest preparation"
fi

START=$(date '+%Y-%m-%d %H:%M:%S')
log "shutting down $VM"
"${VIRSH[@]}" shutdown "$VM" >/dev/null || die "virsh shutdown failed"
for ((i = 0; i < 120; i += 3)); do
  [[ $(vm_state "$VM") == "shut off" ]] && break
  sleep 3
done
if [[ $(vm_state "$VM") != "shut off" ]]; then
  ((FORCE)) || die "$VM did not shut down in 120 s (rerun with --force to power it off)"
  warn "forcing power off"
  "${VIRSH[@]}" destroy "$VM" >/dev/null || die "virsh destroy failed"
fi

log "waiting for the host iGPU hook"
for ((i = 0; i < 90; i += 3)); do
  journalctl --no-pager --since "$START" -t igpu-reset 2>/dev/null | grep -q 'iGPU now on' && break
  sleep 3
done
drv=$(basename "$(readlink "/sys/bus/pci/devices/$GPU/driver" 2>/dev/null)" 2>/dev/null)
if [[ $drv != vfio-pci ]]; then
  warn "iGPU is bound to '${drv:-nothing}', not vfio-pci; waiting a bit"
  sleep 15
  drv=$(basename "$(readlink "/sys/bus/pci/devices/$GPU/driver" 2>/dev/null)" 2>/dev/null)
  [[ $drv == vfio-pci ]] || die "iGPU is on '${drv:-nothing}'; check journalctl -t igpu-reset"
fi
echo "  iGPU on $drv"

log "starting $VM"
"${VIRSH[@]}" start "$VM" >/dev/null || die "virsh start failed"
wait_ssh 300 || die "guest did not come back over SSH within 300 s"
sleep 15

log "guest: enabling GPU, recreating virtual display, restarting Sunshine"
out=$(guest <<'EOF'
$gpu = Get-PnpDevice | Where-Object { $_.InstanceId -like 'PCI\VEN_1002&DEV_164E*' }
if ($gpu) { pnputil /enable-device $gpu.InstanceId | Out-Null }
$err = $null
for ($i = 0; $i -lt 30; $i++) {
  $err = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -like 'AMD*' }).ConfigManagerErrorCode
  if ($err -eq 0) { break }
  Start-Sleep 2
}
if ($err -ne 0) { "RESULT:GPU_FAIL:$err"; return }
"RESULT:GPU_OK"

$LAB = 'C:\ProgramData\Realtek\Audio\RtkConfig'
Get-PnpDevice | Where-Object { $_.InstanceId -like 'ROOT\DISPLAY*' } | ForEach-Object { pnputil /remove-device $_.InstanceId | Out-Null }
& "$LAB\devcon.exe" install "$LAB\vdd\MttVDD.inf" 'Root\MttVDD' | Out-Null
$vdd = $null
for ($i = 0; $i -lt 15; $i++) {
  $vdd = (Get-CimInstance Win32_VideoController | Where-Object { $_.Name -eq 'Virtual Display Driver' }).ConfigManagerErrorCode
  if ($vdd -eq 0) { break }
  Start-Sleep 2
}
"RESULT:VDD:$vdd"

Restart-Service SunshineService -Force -WarningAction SilentlyContinue
$ok = $false
for ($i = 0; $i -lt 90; $i++) {
  Start-Sleep 2
  $l = Get-Content 'C:\Program Files\Sunshine\config\sunshine.log' -ErrorAction SilentlyContinue
  $n = ($l | Select-String 'Sunshine version' | Select-Object -Last 1).LineNumber
  if ($n -and ($l[($n - 1)..($l.Count - 1)] | Select-String 'Found H.264 encoder: h264_amf')) { $ok = $true; break }
}
if ($ok) { "RESULT:SUNSHINE_OK" } else { "RESULT:SUNSHINE_FAIL" }
EOF
)
echo "$out" | sed 's/^/  /'

if grep -q 'RESULT:GPU_FAIL' <<<"$out"; then
  die "GPU came back with an error ($(grep -o 'GPU_FAIL:[0-9]*' <<<"$out")): the iGPU needs a host reboot"
fi
grep -q 'RESULT:VDD:0' <<<"$out" || warn "virtual display is not healthy"
grep -q 'RESULT:SUNSHINE_OK' <<<"$out" || warn "Sunshine did not report the AMD encoder"

for ((i = 0; i < 60; i += 5)); do
  state=$(curl -s -m 5 http://10.100.102.7:47989/serverinfo | grep -o 'state>[A-Z_]*<' | head -1)
  [[ -n $state ]] && break
  sleep 5
done
log "done; Sunshine via gateway: ${state:-no answer}"
echo "  reconnect with Moonlight (the Windows login screen shows up if auto-login is off)"
