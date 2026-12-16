{ pkgs, ... }:
pkgs.buildGoModule {
  pname = "tank2tank-relay";
  version = "0.1.0";

  # Vendored from tank2tank/scripts/stress/relay-daemon at ship-freeze
  # (go-libp2p v0.52.0). Kept in-tree so the skyloft flake builds
  # reproducibly without depending on an external working tree.
  src = pkgs.lib.fileset.toSource {
    root = ./.;
    fileset = pkgs.lib.fileset.unions [
      ./go.mod
      ./go.sum
      ./main.go
    ];
  };

  vendorHash = "sha256-2B6oYLLSj/MVOa8WuhaI3BKBXGsWKioKEKuRk+PvwIc=";

  ldflags = [
    "-s"
    "-w"
  ];

  meta.mainProgram = "stress-relay";
}
