{
  flake.modules.homeManager.languagetool-ngram =
    { lib, ... }:
    {
      key = "languagetool-ngram-options";
      options.programs.languagetool-ngram = {
        enable = lib.mkEnableOption "LanguageTool English n-gram model (~14 GiB) for LTeX";
      };
    };
}
