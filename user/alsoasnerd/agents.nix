{
  config,
  lib,
  pkgs,
  inputs,
  ...
}:

let
  system = pkgs.stdenv.hostPlatform.system;

  # Upstream's checkPhase fails inside the Nix build sandbox: the
  # `command_path_env` test clears the environment (including BWRAP_BIN)
  # and then cannot locate bwrap in a trusted location, so the whole
  # build aborts even though compilation succeeds. Skip upstream tests
  # here; ai-jail is a dependency, not code we are validating.
  aiJail = inputs.ai-jail.packages.${system}.default.overrideAttrs (old: {
    doCheck = false;
  });

  # Plain upstream package: since 3.x `install-hooks` probes
  # `<prefix>/share/ai-memory/hooks`, which is where the Nix build already
  # installs the bundle, so the old `bin/hooks` override is gone. The service
  # (modules/services/ai-memory.nix) defaults to this same derivation.
  aiMemory = inputs.ai-memory.packages.${system}.default;

  aiUsagebar = inputs.ai-usagebar.packages.${system}.default;
  agents = inputs."llm-agents".packages.${system};

  # Official OpenChamber desktop (Electron GUI) from openchamber/openchamber;
  # llm-agents ships only the CLI/server build used by jailed-openchamber.
  openchamberDesktop = inputs.openchamber.packages.${system}.openchamber-desktop;

  # ai-jail exposes the host store read-only plus the user and system
  # profiles, so every tool already reachable on PATH works inside the jail
  # and project dependencies never need to be listed anywhere.
  jailConfig = pkgs.writeText "ai-jail.toml" ''
    network = true
    ssh = true

    # Otherwise every run drops an untracked .ai-jail into the project.
    no_save_config = true

    # SHELL is pinned so agents can spawn a shell even when launched from
    # somewhere that does not export it (desktop entries, ssh commands).
    env_pass = [ "TZ", "SHELL=${pkgs.zsh}/bin/zsh", "GH_TOKEN" ]

    # ~/.nix-profile needs no map: it resolves inside the sandbox through the
    # bound home and /nix, and bwrap cannot put a mount point on a symlink.
    ro_maps = [ "/run/current-system/sw" ]

    rw_maps = [
      "${config.home.homeDirectory}/projects",
      "${config.home.homeDirectory}/.commandcode",
      "${config.home.homeDirectory}/.agents",
      "${config.home.homeDirectory}/.secrets/agents",
      "${config.home.homeDirectory}/.swarmforge",
      "${config.home.homeDirectory}/.config",
      "${config.home.homeDirectory}/.local/bin",

      # Hooks still run as the desktop user and spool here; the server's
      # db/wiki/models moved to /var/lib/ai-memory (system service). Without
      # this map, capture inside the jail degrades to tmpfs and events vanish
      # when the sandbox exits.
      "${config.home.homeDirectory}/.local/share/ai-memory",
    ]

    # ai-jail picks a [commands.<name>] layer by the literal first argv token,
    # not by the agent the binary resolves to; only the built-in aliases
    # (`opencode`, `open-code`) are canonicalized. llm-agents ships the v2
    # binary as `opencode2`, so a [commands.opencode] table would never match
    # and its maps would be silently dropped.
    #
    # ~/.local/share/opencode holds opencode.db (sessions, messages, parts,
    # workspaces) and ~/.local/state/opencode holds prompt history, TUI tabs
    # and server locks. Without these maps both are created on the jail's
    # throwaway tmpfs home, so every session disappears when the jail exits.
    [commands.opencode2]
    rw_maps = [
      "${config.home.homeDirectory}/.opencode",
      "${config.home.homeDirectory}/.local/share/opencode",
      "${config.home.homeDirectory}/.local/state/opencode",
    ]

    [commands.cursor-agent]
    rw_maps = [
      "${config.home.homeDirectory}/.cursor",
      "${config.home.homeDirectory}/.config/cursor",
      "${config.home.homeDirectory}/.local/share/cursor-agent",
    ]

    [commands.agy]
    rw_maps = [ "${config.home.homeDirectory}/.gemini" ]

    # openchamber persists under ~/.config/openchamber, already covered by
    # the global rw_maps, but it launches a managed opencode2 server whose
    # state dirs are only mapped under [commands.opencode2]; without this
    # layer that child server would fall back to the jail's tmpfs home.
    [commands.openchamber]
    rw_maps = [
      "${config.home.homeDirectory}/.opencode",
      "${config.home.homeDirectory}/.local/share/opencode",
      "${config.home.homeDirectory}/.local/state/opencode",
    ]

    # The desktop build is a separate binary, so ai-jail matches this layer
    # by the `openchamber-desktop` token, not by [commands.openchamber]. Its
    # own config/userData lives under ~/.config, already covered globally;
    # the opencode state dirs are the same ones its managed server writes.
    [commands.openchamber-desktop]
    # Mesa's GBM loader looks under /run/opengl-driver, which the jail does
    # not otherwise expose; without this the GPU path fails to open DRI.
    ro_maps = [ "/run/opengl-driver" ]
    rw_maps = [
      "${config.home.homeDirectory}/.opencode",
      "${config.home.homeDirectory}/.local/share/opencode",
      "${config.home.homeDirectory}/.local/state/opencode",
    ]

    # dsh keeps profiles, sessions and logs under ~/.dsh (DSH_HOME), which
    # no global rw_map covers; its shared ~/.agents root is already mapped
    # globally, so .dsh is the only dir this layer needs.
    [commands.dsh]
    rw_maps = [ "${config.home.homeDirectory}/.dsh" ]

    # freebuff keeps everything under ~/.config/manicode (FREEBUFF_CONFIG_DIR,
    # default <home>/.config/manicode), which the global rw_maps already cover,
    # so it needs no [commands.freebuff] layer.

  '';

  # Resolved through the store path: a stray ai-jail earlier in PATH (an
  # old ~/.local/bin copy, say) would otherwise silently win and enforce
  # the wrong policy.
  #
  # `localBin`: ai-jail builds the sandbox PATH from the launcher's
  # environment and prunes entries that are not mounted inside, so the
  # caller's shell cannot be trusted to provide ~/.local/bin. Opt in only
  # where the agent is installed there — prepending it also shadows the
  # profile copy of tools whose ~/.local/bin symlink is older.
  #
  # `gitSsh`: pins the ssh config so the agent never reads the host's
  # ~/.ssh/config from inside the sandbox.
  mkJailedAgent =
    {
      name,
      command,
      localBin ? false,
      gitSsh ? false,
      extraEnv ? [ ],
      extraArgs ? [ ],
    }:
    pkgs.writeShellApplication {
      inherit name;
      text = ''
        ${lib.optionalString localBin ''export PATH="${config.home.homeDirectory}/.local/bin:$PATH"''}
        exec ${aiJail}/bin/ai-jail \
          ${lib.optionalString gitSsh ''--env "GIT_SSH_COMMAND=ssh -F /dev/null" ''}${lib.concatMapStrings (entry: ''--env "${entry}" '') extraEnv}${lib.concatMapStrings (arg: "${arg} ") extraArgs}--docker ${command} "$@"
      '';
    };

  # The CLI writes back to this file when the TUI's settings overlay saves,
  # so it is seeded only when absent instead of linked or overwritten.
  aiUsagebarConfig = pkgs.writeText "ai-usagebar-config.toml" ''
    [ui]
    primary = "commandcode"
  '';

  # `install-hooks` bakes its own store path into every hook command it writes,
  # so the first GC after an ai-memory bump leaves Command Code spawning a
  # deleted binary: hooks exit 127, capture stops silently, and the MCP tools
  # then answer from the default scope because nothing ever publishes the
  # active-project pointer. This wrapper is regenerated on every switch at a
  # path that never changes, so the hook commands outlive the store path.
  #
  # The data dir stays user-owned: the server owns /var/lib/ai-memory, and the
  # hook only needs it for the spool, session state and capture policy.
  aiMemoryHook = pkgs.writeShellApplication {
    name = "ai-memory-hook";
    text = ''
      event="''${1:-}"
      if [ -z "$event" ]; then
        echo "usage: ai-memory-hook <session-start|pre-tool-use|post-tool-use|stop>" >&2
        exit 2
      fi

      exec ${aiMemory}/bin/ai-memory \
        --data-dir ${config.home.homeDirectory}/.local/share/ai-memory \
        hook --event "$event" --agent command-code \
        --server-url "''${AI_MEMORY_HOOK_URL:-http://127.0.0.1:49374}"
    '';
  };

  # Command Code owns ~/.commandcode/settings.json and writes back to it, so
  # the hooks cannot be linked or replaced wholesale: this merges them in,
  # touching only hook entries that call ai-memory and leaving every other key
  # (the CLI's own worktree settings, hooks of other tools) alone.
  commandCodeHookMerge = pkgs.writeText "command-code-hook-merge.py" ''
    import json
    import os
    import sys
    import tempfile

    HOOKS = {
        "SessionStart": "session-start",
        "PreToolUse": "pre-tool-use",
        "PostToolUse": "post-tool-use",
        "Stop": "stop",
    }

    def is_ai_memory(group):
        if not isinstance(group, dict):
            return False
        for hook in group.get("hooks", []):
            if isinstance(hook, dict) and "ai-memory" in str(hook.get("command", "")):
                return True
        return False

    def main():
        path, wrapper = sys.argv[1], sys.argv[2]
        try:
            with open(path, encoding="utf-8") as handle:
                settings = json.load(handle)
        except FileNotFoundError:
            settings = {}
        if not isinstance(settings, dict):
            return 0

        hooks = settings.get("hooks")
        if not isinstance(hooks, dict):
            hooks = {}

        changed = False
        for event, name in HOOKS.items():
            existing = hooks.get(event)
            if not isinstance(existing, list):
                existing = []
            kept = [group for group in existing if not is_ai_memory(group)]
            desired = kept + [
                {"hooks": [{"type": "command", "command": f"{wrapper} {name}"}]}
            ]
            if desired != existing:
                changed = True
                hooks[event] = desired

        if not changed:
            return 0

        settings["hooks"] = hooks
        directory = os.path.dirname(path)
        os.makedirs(directory, exist_ok=True)
        handle, temp = tempfile.mkstemp(dir=directory, prefix=".settings.", suffix=".json")
        with os.fdopen(handle, "w", encoding="utf-8") as out:
            json.dump(settings, out, indent=2)
            out.write("\n")
        os.replace(temp, path)
        return 0

    sys.exit(main())
  '';

in
{
  home.packages = [
    aiJail
    aiMemory
    aiUsagebar
    agents.opencode2
    agents.command-code
    agents.cursor-agent
    agents.antigravity-cli
    agents.freebuff
    agents.openchamber
    openchamberDesktop
    agents.dsh

    (mkJailedAgent {
      name = "jailed-opencode";
      command = "opencode2";
    })
    (mkJailedAgent {
      name = "jailed-cc";
      command = "cmd";
      localBin = true;
      gitSsh = true;
    })
    (mkJailedAgent {
      name = "jailed-freebuff";
      command = "freebuff";
      localBin = true;
      gitSsh = true;
    })
    (mkJailedAgent {
      name = "jailed-cursor";
      command = "cursor-agent";
    })
    (mkJailedAgent {
      name = "jailed-agy";
      command = "agy";
    })
    (mkJailedAgent {
      name = "jailed-openchamber";
      command = "openchamber";
      extraEnv = [ "OPENCHAMBER_ALLOW_REMOTE_OPENAI_COMPAT_URLS=true" ];
    })
    # Electron GUI inside the jail: --display passes the validated Wayland
    # socket (niri), --gpu the GPU devices, and --audio the PipeWire/
    # PulseAudio sockets plus /dev/snd for microphone input (dictation);
    # without them the desktop fails to start, renders in software, or
    # cannot capture audio. Deliberately no --systemd-user: the session
    # bus would let jailed code create host user services, and the D-Bus
    # errors it causes (bus parse, notifier transport) do not affect
    # capture, which goes through PulseAudio/PipeWire directly.
    # --no-sandbox: the packaged chrome-sandbox helper sits in the immutable
    # store (owned by the build user, mode 0555), so Electron's SUID-sandbox
    # check FATALs before startup; bwrap already provides the isolation
    # Chromium's own sandbox would add here.
    # LD_LIBRARY_PATH: the bundled sherpa-onnx native addon (dictation) is
    # shipped unpatched (dontFixup), so dlopen cannot find libstdc++.so.6
    # inside the jail; expose the C++ runtime from stdenv explicitly.
    (mkJailedAgent {
      name = "jailed-ocd";
      command = "openchamber-desktop --no-sandbox";
      extraArgs = [
        "--display"
        "--gpu"
        "--audio"
      ];
      extraEnv = [
        "OPENCHAMBER_ALLOW_REMOTE_OPENAI_COMPAT_URLS=true"
        "LD_LIBRARY_PATH=${pkgs.stdenv.cc.cc.lib}/lib"
      ];
    })
    (mkJailedAgent {
      name = "jailed-dsh";
      command = "dsh";
    })
  ];

  # chezmoi: dot_config/opencode. opencode.json goes through the Home Manager
  # module, which injects $schema and renders the file itself; the two files
  # that have no module option are linked directly from the payload dir.
  # The module gets the llm-agents build as its package rather than null: its
  # warnings option calls lib.getVersion on cfg.package unconditionally, so a
  # null package aborts evaluation of the whole system. Naming the same
  # derivation still keeps pkgs.opencode out of the profile.
  programs.opencode = {
    enable = true;
    package = agents.opencode2;
  };

  # ai-jail refuses a symlinked ~/.ai-jail unless the target is owned by the
  # user, which a store path never is, so the generated config is copied into
  # place instead of linked.
  home.activation.aiJailConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -m 0644 ${jailConfig} ${config.home.homeDirectory}/.ai-jail
  '';

  # ai-jail skips a map whose source is missing on the host, and PATH
  # pruning then drops the entry inside the sandbox, so ~/.local/bin has
  # to exist even before anything is installed into it.
  home.activation.localBin = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -d -m 0755 ${config.home.homeDirectory}/.local/bin
  '';

  # Same rule for opencode's state dirs: if they do not exist on the host the
  # rw_maps in [commands.opencode2] are skipped and the sandbox falls back to
  # tmpfs, which is exactly how sessions get lost on a fresh account.
  home.activation.opencodeDataDirs = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -d -m 0755 ${config.home.homeDirectory}/.local/share/opencode
    $DRY_RUN_CMD install -d -m 0755 ${config.home.homeDirectory}/.local/state/opencode
  '';

  # Same rule for dsh: ~/.dsh does not exist on a fresh account, so without
  # this the [commands.dsh] rw_map is skipped and dsh's profiles/sessions
  # land on the jail's tmpfs home.
  home.activation.dshDataDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -d -m 0755 ${config.home.homeDirectory}/.dsh
  '';

  home.activation.aiUsagebarConfig = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    if [ ! -e ${config.home.homeDirectory}/.config/ai-usagebar/config.toml ]; then
      $DRY_RUN_CMD install -Dm0644 ${aiUsagebarConfig} ${config.home.homeDirectory}/.config/ai-usagebar/config.toml
    fi
  '';

  home.activation.aiMemoryCommandCodeHooks = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -Dm0755 ${aiMemoryHook}/bin/ai-memory-hook ${config.home.homeDirectory}/.local/bin/ai-memory-hook
    $DRY_RUN_CMD ${pkgs.python3}/bin/python3 ${commandCodeHookMerge} \
      ${config.home.homeDirectory}/.commandcode/settings.json \
      ${config.home.homeDirectory}/.local/bin/ai-memory-hook
  '';

  # The hook-only data dir the ai-jail map above and aiMemoryHook point at.
  # The server's state lives in /var/lib/ai-memory; hooks only need this for
  # the spool and per-agent session state.
  home.activation.aiMemoryHookDataDir = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    $DRY_RUN_CMD install -d -m 0700 ${config.home.homeDirectory}/.local/share/ai-memory
  '';
}
