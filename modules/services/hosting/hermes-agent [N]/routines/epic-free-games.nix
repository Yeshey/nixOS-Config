{ ... }:
{
  flake.modules.nixos.hermes-agent =
    {
      config,
      lib,
      pkgs,
      ...
    }:
    let
      cfg = config.services.hermes-agent-setup;
      ecfg = cfg.routines.epicFreeGames;
      hermesCfg = config.services.hermes-agent;
      hermesHome = "${hermesCfg.stateDir}/.hermes";

      epicSkill = ''
        ---
        name: epic-free-games
        description: Claim free Epic Games Store titles using Hermes's integrated browser (CloakBrowser), Vault (only if signed out), and Telegram, and self-schedule extra one-shot runs when mid-week or daily drops appear.
        ---

        # Epic Free Games Claimer

        ## 1. Check current & upcoming free games
        Run this command first to list all `FREE NOW` and `UPCOMING` 100%-off offers:

        ```bash
        curl -sS "https://store-site-backend-static.ak.epicgames.com/freeGamesPromotions?locale=en-US&country=${ecfg.country}&allowCountries=${ecfg.country}" | jq -r '
          .data.Catalog.searchStore.elements[]
          | select(.promotions != null)
          | .title as $title
          | ((.catalogNs.mappings[0].pageSlug // .productSlug // .urlSlug // "") | split("/")[0]) as $slug
          | (if .offerType == "BUNDLE" then "bundles" else "p" end) as $kind
          | (if $slug != "" then "https://store.epicgames.com/en-US/\($kind)/\($slug)" else "https://store.epicgames.com/en-US/free-games" end) as $url
          | (
              (.promotions.promotionalOffers[]?.promotionalOffers[]?
                | select(.discountSetting.discountPercentage == 0)
                | {status: "FREE NOW", title: $title, url: $url, start: .startDate, end: .endDate}),
              (.promotions.upcomingPromotionalOffers[]?.promotionalOffers[]?
                | select(.discountSetting.discountPercentage == 0)
                | {status: "UPCOMING", title: $title, url: $url, start: .startDate, end: .endDate})
            )
          | "[\(.status)] \(.title) | \(.url) | \(.start) -> \(.end)"
        '
        ```

        ## 2. Open Epic Games Store and check login status FIRST
        - Use `browser_exec` (your integrated stealth CloakBrowser in Bot Screen) and **always call `activate_tab(current_tab())`** so the active page is visible on Bot Screen.
        - **Check if an Epic Games account is already logged in first** (look at the top-right account menu / avatar / username on `store.epicgames.com`).
        - **If an account is already logged in, ALWAYS use that already-logged-in account.** Do **not** sign out, do **not** switch accounts, and do **not** run a Vault login.
        - Only if the browser is actually signed out (shows "Sign In" or redirects to login during checkout), use `browser_vault` to sign into Epic Games. If 2FA or a CAPTCHA blocks login, stop and notify the user on Telegram so they can finish it in Bot Screen.

        ## 3. Claim every `FREE NOW` game
        For each `FREE NOW` title:
        - Navigate to its store URL (or `https://store.epicgames.com/en-US/free-games` if the slug fails) and focus the tab (`activate_tab(current_tab())`).
        - If it already shows **In Library**, record it as already owned and move on.
        - Otherwise click **Get** (or add to cart → **Check Out**) → **Place Order** and confirm the order succeeds.

        ## 4. Check for extra drops this week and self-schedule
        Inspect the `UPCOMING` `startDate` values from Step 1:
        - **Normal week** (earliest upcoming drop is next Thursday at ~11:00 ET / 16:00 UTC or later): do nothing — the weekly `Epic Free Games` routine already covers it.
        - **Extra drop sooner than next Thursday** (e.g., December daily mystery games or mid-week giveaways):
          1. Check existing jobs with `hermes cron list` (or your cron tool) so you don't create duplicates for the same drop timestamp.
          2. Schedule a **one-shot** cron job (`repeat = 1`, skill `epic-free-games`, deliver `${ecfg.deliver}`) for `startDate + 5 minutes` with the same Epic Free Games claim prompt so it claims that drop and checks for the next one automatically.

        ## 5. Summary
        Reply concisely with:
        - Games claimed (and any already in library)
        - Any login/CAPTCHA/checkout issue needing user help
        - Whether an extra one-shot run was scheduled (and for when)
      '';

      epicPrompt = pkgs.writeText "epic-free-games-prompt.txt" ''
        Follow the `epic-free-games` skill to claim all currently free Epic Games Store titles using your integrated browser (`browser_exec`), focusing your active tab on Bot Screen (`activate_tab(current_tab())`).

        Important: First check if an Epic Games account is already logged in on `store.epicgames.com`. If already logged in, use that already-logged-in account (do not log out or re-login). Only use `browser_vault` if the session is actually signed out.

        After claiming all `FREE NOW` games, inspect the `UPCOMING` free game dates from the Epic promotions API: if any upcoming free game starts before next Thursday's weekly drop and is not already scheduled, schedule a one-shot cron job (`repeat=1`, skill `epic-free-games`, deliver `${ecfg.deliver}`) for 5 minutes after its `startDate` with this same task.

        Finish with a brief summary of what was claimed, already owned, or scheduled.
      '';

      setupScript = pkgs.writeShellApplication {
        name = "hermes-epic-free-games-setup";
        runtimeInputs = [
          hermesCfg.package
          pkgs.coreutils
          pkgs.jq
          pkgs.util-linux
        ];
        text = ''
          set -euo pipefail

          HERMES_HOME=${lib.escapeShellArg hermesHome}
          JOB_NAME="Epic Free Games"
          prompt="$(cat ${epicPrompt})"
          jobs_json="$HERMES_HOME/cron/jobs.json"

          install -d -o ${hermesCfg.user} -g ${hermesCfg.group} -m 0750 \
            ${lib.escapeShellArg hermesCfg.stateDir} \
            "$HERMES_HOME" \
            "$HERMES_HOME/cron"

          existing_id=""
          if [ -r "$jobs_json" ]; then
            existing_id="$(jq -r --arg name "$JOB_NAME" \
              '(.jobs // .) | map(select(.name == $name)) | .[0].id // empty' \
              "$jobs_json" 2>/dev/null || true)"
          fi

          if [ -n "$existing_id" ]; then
            runuser -u ${hermesCfg.user} -- env \
              HOME=${lib.escapeShellArg hermesCfg.stateDir} \
              HERMES_HOME="$HERMES_HOME" \
              hermes cron edit "$existing_id" \
                --schedule ${lib.escapeShellArg ecfg.schedule} \
                --prompt "$prompt" \
                --timezone ${lib.escapeShellArg ecfg.timezone} \
                --deliver ${lib.escapeShellArg ecfg.deliver} \
                --skill epic-free-games \
                --catch-up on
          else
            runuser -u ${hermesCfg.user} -- env \
              HOME=${lib.escapeShellArg hermesCfg.stateDir} \
              HERMES_HOME="$HERMES_HOME" \
              hermes cron create \
                ${lib.escapeShellArg ecfg.schedule} \
                "$prompt" \
                --name "$JOB_NAME" \
                --timezone ${lib.escapeShellArg ecfg.timezone} \
                --deliver ${lib.escapeShellArg ecfg.deliver} \
                --skill epic-free-games \
                --catch-up on
          fi
        '';
      };
    in
    {
      options.services.hermes-agent-setup.routines.epicFreeGames = {
        enable = lib.mkEnableOption "Weekly Hermes routine to claim free Epic Games Store titles with automatic extra-drop scheduling";

        schedule = lib.mkOption {
          type = lib.types.str;
          default = "5 11 * * 4";
          description = "Cron schedule for the weekly Epic Free Games check (default: Thursdays 11:05 ET, 5 min after Epic's drop).";
        };

        timezone = lib.mkOption {
          type = lib.types.str;
          default = "America/New_York";
          description = "IANA timezone for the weekly Epic Free Games cron schedule.";
        };

        country = lib.mkOption {
          type = lib.types.str;
          default = "PT";
          description = "Two-letter country code passed to Epic's freeGamesPromotions endpoint.";
        };

        deliver = lib.mkOption {
          type = lib.types.str;
          default =
            if cfg.telegramHomeChannel != "" then
              "telegram:${cfg.telegramHomeChannel}"
            else
              "local";
          description = "Hermes cron delivery target for Epic Free Games summaries.";
        };
      };

      config = lib.mkIf (cfg.enable && ecfg.enable) {
        services.hermes-agent.hermesHomeFiles = {
          "skills/epic-free-games/SKILL.md" = epicSkill;
        };

        systemd.services.hermes-epic-free-games-setup = {
          description = "Provision declarative weekly Epic Free Games routine in Hermes";
          wantedBy = [ "multi-user.target" ];
          before = [ "hermes-agent.service" ];
          after = [
            "local-fs.target"
            "systemd-tmpfiles-setup.service"
          ];
          serviceConfig = {
            Type = "oneshot";
            RemainAfterExit = true;
            ExecStart = lib.getExe setupScript;
          };
        };

        systemd.services.hermes-agent = {
          after = [ "hermes-epic-free-games-setup.service" ];
          wants = [ "hermes-epic-free-games-setup.service" ];
        };
      };
    };
}
