{ inputs, ... }:
{
  flake.modules.homeManager.desktop-apps-flatpak =
    {
      imports = [ inputs.nix-flatpak.homeManagerModules.nix-flatpak ];
      services.flatpak.packages = [
        # { appId = "io.github.kolunmi.Bazaar"; origin = "flathub"; } # Doesn't support user repos yet
        { appId = "dev.vencord.Vesktop"; origin = "flathub"; }
        { appId = "com.rafaelmardojai.Blanket"; origin = "flathub"; }
        { appId = "com.bitwarden.desktop"; origin = "flathub"; }
        { appId = "org.qbittorrent.qBittorrent"; origin = "flathub"; }
        { appId = "com.stremio.Stremio"; origin = "flathub"; }
        { appId = "com.usebottles.bottles"; origin = "flathub"; }
        { appId = "org.luanti.luanti"; origin = "flathub"; }
        { appId = "io.gitlab.adhami3310.Impression"; origin = "flathub"; }
        { appId = "com.github.wwmm.easyeffects"; origin = "flathub"; }
        { appId = "sh.ppy.osu"; origin = "flathub"; }
        { appId = "dev.deedles.Trayscale"; origin = "flathub"; }
        { appId = "org.blender.Blender"; origin = "flathub"; }
        { appId = "one.ablaze.floorp"; origin = "flathub"; }
      ];
    };
}