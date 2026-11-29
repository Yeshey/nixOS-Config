# if symbols don't work in chromium browsers, toggle "terminal.integrated.gpuAcceleration" = "off";
{ ... }:
{
  flake.modules.nixos.code-server =
    { pkgs, ... }:
    let
      internalPort = 2998;
      user = "yeshey";
    in
    {
      services.code-server = {
        enable = true;
        host = "127.0.0.1";
        port = internalPort;
        user = user;
        extraPackages = [ pkgs.openssl ];
        extraArguments = [
          "--auth=none"
          "--extensions-dir=/home/${user}/.local/share/code-server/extensions"
        ];
      };
    };
}