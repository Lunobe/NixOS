{
  lib,
  pkgs,
  ...
}: let
  domain = "win11";
  gpu = "0000:0d:00.0";
  audio = "0000:0d:00.1";
  ids = ["1002:164e" "1002:1640"];
  guestBus = 3;
  assetsDir = "/run/libvirt-igpu";
in {
  boot.kernelParams = ["vfio-pci.ids=${lib.concatStringsSep "," ids}"];
  boot.initrd.kernelModules = ["vfio_pci" "vfio" "vfio_iommu_type1"];

  # Docker loads br_netfilter anyway; without these the host firewall filters
  # the router VM's bridged traffic on br0.
  boot.kernelModules = ["br_netfilter"];
  boot.kernel.sysctl = {
    "net.bridge.bridge-nf-call-iptables" = 0;
    "net.bridge.bridge-nf-call-ip6tables" = 0;
    "net.bridge.bridge-nf-call-arptables" = 0;
  };

  # The iGPU has no usable reset: a guest restored from managed save comes up with error 43.
  virtualisation.libvirtd.onShutdown = "shutdown";

  # Rebinding amdgpu alone does not reset the card; it only helps together with
  # the guest disabling the GPU before shutdown.
  virtualisation.libvirtd.hooks.qemu.igpu-reset = pkgs.writeShellScript "igpu-reset" ''
    export PATH=${lib.makeBinPath [pkgs.coreutils pkgs.util-linux]}
    [ "$1" = ${domain} ] && [ "$2" = release ] && [ "$3" = end ] || exit 0
    rebind() {
      dev=/sys/bus/pci/devices/$1
      [ -e "$dev/driver" ] && echo "$1" > "$dev/driver/unbind"
      echo "$2" > "$dev/driver_override"
      echo "$1" > /sys/bus/pci/drivers_probe
    }
    rebind ${gpu} amdgpu
    for _ in $(seq 30); do
      [ "$(basename "$(readlink /sys/bus/pci/devices/${gpu}/driver)")" = amdgpu ] && break
      sleep 1
    done
    sleep 3
    rebind ${gpu} vfio-pci
    rebind ${audio} vfio-pci
    logger -t igpu-reset "iGPU now on $(basename "$(readlink /sys/bus/pci/devices/${gpu}/driver)")"
  '';

  services.udev.extraRules = ''
    SUBSYSTEM=="drm", KERNELS=="${gpu}", TAG-="seat", TAG-="master-of-seat", TAG-="uaccess", ENV{ID_SEAT}="seat-igpu"
  '';

  # The guest's AMD driver reads the VBIOS from ACPI VFCT; the host's table is over
  # QEMU's 64 KiB -acpitable limit, so it is cut down to the iGPU image on guest bus ${toString guestBus}.
  systemd.services.igpu-assets = {
    description = "Extract the iGPU VBIOS and a trimmed VFCT table for ${domain}";
    wantedBy = ["multi-user.target"];
    before = ["libvirtd.service"];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      UMask = "0022";
    };
    script = ''
      ${pkgs.python3}/bin/python3 -I ${./assets/extract-vfct.py} /sys/firmware/acpi/tables/VFCT ${assetsDir} \
        --device ${builtins.head ids} --guest-bus ${toString guestBus}
    '';
  };
}
