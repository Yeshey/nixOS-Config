{
  name = "LiteLLM maintenance";
  enabled = true;
  agent = "orchestrator";
  model = "omniroute/auto/smart";
  cron = "0 9 * * 1";
  timezone = "Europe/Lisbon";
  session = "session:litellm-maintenance";
  telegramChatId = "1173067555";
  timeoutSeconds = 7200;
  tools = [
    "ls"
    "read"
    "write"
    "edit"
    "apply_patch"
    "exec"
    "process"
    "web_search"
    "tavily_search"
    "tavily_extract"
    "message"
    "sessions_spawn"
    "sessions_yield"
    "subagents"
  ];

  prompt = ''
    This is a weekly automation.
    Maintain the LiteLLM configuration in your own checkout at
    ~/projects/nixOS-Config/modules/services/hosting/litellm [N]/litellm.nix.
    Inspect that file and the current Git diff first. Preserve unrelated edits.

    Check repository state, pull latests changes.

    Read memory/litellm-maintenance.md in your workspace at the start of each run.
    You may create and update this file to track pending integrations, required
    credentials or host changes, tested models, dated failures, and open PR URLs.
    Review pending items before repeating research. Keep entries concise, update
    resolved items, and never store secret values. You may also create your own 
    skills to avoid repeated work.

    This task authorizes changes to that LiteLLM module, its adjacent README.md,
    and the OpenClaw _playground folder. It authorizes pushing a dedicated
    proposal branch and opening a pull request for review. It does not authorize
    pushing non-playground changes directly to main, merging a PR, deploying
    the host, or changing the host's encrypted secrets or credential wiring.

    Use the model-benchmarks skill to compare configured models and promising
    new models available through free API endpoints. You may repair that skill
    inside _playground when official endpoints or schemas change.

    Search for current free API models, prioritizing providers already configured.
    Verify exact model IDs, API URLs, pricing, and quotas against official provider
    documentation. If a provider requires new credentials or host
    wiring, or a new provider with a free tier that could be used is found,
    report what is needed and leave that integration pending.
    ALWAYS check with official sources. third party sources may be outdated or
    wrong, treat those as suggestions, and if you can't find official information,
    then test the endpoints.

    Use subagents when handy, for example for research, probing endpoints, 
    comparing agents through the benchmarks, etc.

    Make focused model-list improvements only when supported by current
    documentation and observed API behavior. LiteLLM only fronts local models
    and Google AI Studio models; fallback chains are handled by OmniRoute.
    Don't rush to remove models that don't work right now through the API, the 
    service might be saturated or down. Keep a list of tested models or even build 
    a service in your playground that tests models every couple of days which you 
    could check the logs of (be careful to not waste tokens and requests). 
    The environment is yours, be creative.
    Distinguish invalid model IDs from expired credentials,
    exhausted quotas, rate limits, and temporary provider failures.
    Respect Retry-After and avoid repeated retry loops.

    Probe at most five candidate models across the entire run, using small
    requests within documented free quotas. Count a candidate as working only
    when response or service evidence confirms it served the request.

    Production LiteLLM on port 4000 and OpenClaw's provider URL must stay unchanged.
    If no justified changes are needed, skip rebuilds and unnecessary PRs.

    The rebuild helper automatically publishes only the applied _playground.
    Commit only this task's LiteLLM module and adjacent
    README changes, push a dedicated proposal branch, and open a PR.
    Exclude unrelated changes and playground changes published by the helper.
    Telegram delivery is handled automatically.
  '';
}