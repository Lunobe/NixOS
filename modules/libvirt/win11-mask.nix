# Builds the anti-VM masking assets for the win11 domain and returns the domain
# XML with their store paths substituted. The trimmed VFCT and iGPU ROM are cut
# from the host's ACPI at boot (see igpu.nix), so those two stay runtime paths.
{pkgs}: let
  smbiosExtra = pkgs.runCommand "smbios-extra.bin" {nativeBuildInputs = [pkgs.python3];} ''
    python3 -I ${./assets/mksmbios.py} $out
  '';

  ssdtThermal = pkgs.runCommand "ssdt-thermal.aml" {nativeBuildInputs = [pkgs.acpica-tools];} ''
    cp ${./assets/ssdt-thermal.asl} thermal.asl
    iasl -p thermal thermal.asl
    cp thermal.aml $out
  '';
in
  pkgs.replaceVars ./domains/win11.xml {
    smbiosExtra = "${smbiosExtra}";
    ssdtThermal = "${ssdtThermal}";
    igpuRom = "/run/libvirt-igpu/igpu-164e.rom";
    vfctIgpu = "/run/libvirt-igpu/vfct-igpu.bin";
  }
