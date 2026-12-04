# win11 guest — reference copies and how to redo the in-guest setup

These files are **not applied by Nix** — Windows owns them. They are reference copies of
what was configured inside the `win11` guest, so the setup can be reproduced on a fresh
Windows. Access the guest over SSH: `ssh -p 2222 beluno@10.100.102.7` (PowerShell shell;
feed multi-line scripts as `powershell -EncodedCommand <base64 utf-16le>`, `scp`/sftp is
flaky). All device installs work because the SSH session is elevated.

## Files here

- `pre-shutdown.ps1` / `post-boot.ps1` (+ `.cmd` wrappers) — the error-43 workaround scripts.
- `scripts.ini` / `gpt.ini` — local Group Policy registration of the above (UTF-16LE for scripts.ini).
- `sunshine.conf` — Sunshine config (AMD adapter, `ensure_only_display`, auto res/refresh).
- `vdd_settings.xml` + `user_edid.bin` — Virtual Display Driver settings + custom Dell U2723QE EDID.
- `apps.json` — Sunshine apps (Desktop, Steam Big Picture).

## Lab folder (hidden)

The error-43 scripts, `devcon.exe` and a copy of the VDD driver live in
`C:\ProgramData\Realtek\Audio\RtkConfig\` — deliberately innocuous (blends with Realtek
audio data) but under `ProgramData`, so it inherits the ACLs those scripts need (SYSTEM +
Administrators full, Users read/write). GPO startup/shutdown scripts run as SYSTEM. No Hidden attribute (a hidden
folder is itself a tell). The VDD's own `C:\VirtualDisplayDriver\` path is dictated by the
driver and can't move.

## Reproduction order on a fresh Windows

1. **AMD iGPU driver** — Windows Update installs it automatically (device `VEN_1002&DEV_164E`
   → "AMD Radeon(TM) Graphics"); `amfrt64.dll` must be present for Sunshine's AMF encoder.
2. **Sunshine** — `winget install LizardByte.Sunshine`. Write `sunshine.conf`; set web creds
   with `sunshine.exe --creds beluno <password>` (password is not stored in the repo).
3. **Virtual Display Driver** — `winget install VirtualDrivers.Virtual-Display-Driver`. The
   package ships `devcon.exe` (Dependencies\) and `SignedDrivers\x86\VDD\MttVDD.*`. Put
   `vdd_settings.xml` + `user_edid.bin` in `C:\VirtualDisplayDriver\`, trust the SignPath
   signer cert (add the DLL's Authenticode signer to LocalMachine\TrustedPublisher), then
   `devcon install MttVDD.inf Root\MttVDD`. Monitor then reports **DELL U2723QE**.
4. **Audio** — extract `SteamStreamingSpeakers.{inf,sys,cat}` (Windows10\x64,
   Microsoft-WHCP-signed) from `Steam\bin\drivers.exe`; install with
   `pnputil /add-driver <inf> /install` and make "Steam Streaming Speakers" the default playback
   device (Sunshine loopback-captures it for the Moonlight stream). Its stock format is already a
   proper `WAVEFORMATEXTENSIBLE`, which Sunshine requires — never overwrite it with a bare 18-byte
   `WAVEFORMATEX` (Sunshine then reads garbage bit-depth and drops all stream audio). Leave
   Sunshine's `audio_sink`/`virtual_sink`/`external_audio` unset. No microphone: the guest gets
   no host mic and the Steam Streaming Microphone driver is not installed.
5. **Error-43 scripts** — copy `pre-shutdown.*`/`post-boot.*` + `devcon.exe` + `vdd\MttVDD.*`
   into the lab folder; install `gpt.ini` + `scripts.ini` under
   `C:\Windows\System32\GroupPolicy\`; `gpupdate /target:computer /force`; disable Fast
   Startup (`HiberbootEnabled=0`).

## Registry / system tweaks (persistent, set by hand)

- **MPO off** — `HKLM\SOFTWARE\Microsoft\Windows\Dwm` `OverlayTestMode`=5. Without it, AMD
  multi-plane overlays are not captured by Desktop Duplication → white rectangles over the
  stream. Needs a reboot to fully apply.
- **Autologon** — Winlogon `AutoAdminLogon`=1, `DefaultUserName`=Beluno,
  `DefaultDomainName`=DESKTOP-KE5BF11, `DefaultPassword`=<password>. Without it the capture
  breaks on the login-screen→session transition (full white screen).
- **No power saving** — `powercfg` monitor/standby/hibernate/disk-timeout = 0 (AC+DC),
  `/hibernate off`, screensaver off. **Critical:** an iGPU-passthrough VM must never sleep —
  S3 corrupts the iGPU (error 43) and only a host reboot recovers it.
- **Aged install date** — `HKLM\...\CurrentVersion` `InstallDate`/`InstallTime` + profile
  folder timestamps → 2026-03-04 (so it doesn't look freshly installed).
- **Ghost device cleanup** — `pnputil /remove-device` for Status=Unknown devices matching
  `VEN_1B36|VEN_1AF4|QEMU` (removed 22). `ACPI\QEMU0002` can't be removed (declared in ACPI).
- **sshd keepalive** — `C:\ProgramData\ssh\sshd_config` `ClientAliveInterval 15` /
  `ClientAliveCountMax 3`, so dead connections are pruned fast
  (validate with `sshd.exe -t` and restart sshd from a SYSTEM scheduled task — a restart over your
  own ssh session kills it between Stop and Start and locks you out).

## Capture notes

- Sunshine capture backend is Desktop Duplication (`ddx`); `capture=wgc` fails here (Error 503
  on the headless VDD).
- Safe restart cycle for the iGPU: `restart-win11` (host) or an ACPI reboot/shutdown — never
  Force Off / `virsh destroy` / let it sleep (→ error 43 → host reboot).
