{
  config,
  lib,
  pkgs,
  ...
}: let
  libvirtPackage = config.virtualisation.libvirtd.package;

  wrap = name: runtimeInputs:
    pkgs.runCommand name {nativeBuildInputs = [pkgs.makeWrapper];} ''
      install -Dm755 ${./scripts + "/${name}.sh"} $out/libexec/${name}
      patchShebangs $out/libexec/${name}
      makeWrapper $out/libexec/${name} $out/bin/${name} \
        --prefix PATH : ${lib.makeBinPath (runtimeInputs ++ [pkgs.coreutils pkgs.gnugrep pkgs.gnused pkgs.gawk pkgs.systemd libvirtPackage])}
    '';

  restartWin11 = wrap "restart-win11" [pkgs.openssh pkgs.curl pkgs.python3];
in {
  environment.systemPackages = [restartWin11];

  # win11 guest, reached through the gateway's WAN (DNAT 2222 -> guest:22).
  programs.ssh.knownHosts.win11-guest = {
    hostNames = ["[10.100.102.7]:2222"];
    publicKey = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIJjFtfOTRTQ/M0fSq7dJc94DGG8n0+1ZLs77rNBHlWTX";
  };
}
