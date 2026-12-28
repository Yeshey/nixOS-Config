{
  flake.modules.homeManager.yeshey =
  { config, lib, ... }:
  let
    dataPath = config.yeshey.dataStoragePath;
  in {
    xdg = {
      enable = true;
      userDirs = {
        enable = true;
        createDirectories = lib.mkDefault true;
        
        documents = lib.mkDefault "${dataPath}/PersonalFiles";
        download  = lib.mkDefault "${dataPath}/Downloads";
        music     = lib.mkDefault "${dataPath}/PersonalFiles/Timeless/Music";
      };
    };

    gtk = {
      enable = true;
      gtk3.bookmarks = [
        "file://${config.xdg.userDirs.documents} Documents"
        "file://${config.xdg.userDirs.download} Downloads"
        "file://${config.xdg.userDirs.music} Music"
        "file://${config.xdg.userDirs.documents}/Timeless/Syncthing Syncthing"
        "file://${config.xdg.dataHome}/applications DesktopFiles"
        "sftp://hyrulecastle Hyrule Castle"
        "sftp://kakariko Kakariko"
        "sftp://oracle Oracle"
        "sftp://a70/data/data/com.termux.nix/files/home A70"
      ];
    };
  };
}