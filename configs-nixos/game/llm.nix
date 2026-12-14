# Local LLM playground: llama-swap in front of CUDA llama.cpp, one model loaded
# at a time. Web UI and OpenAI-compatible API on :8080 (localhost + tailnet).
#
# The GGUF files and lamq packs are not in the Nix store; fetch them once (as
# tfc) with
#   llm-fetch-models            # all of them, ~100 GB
#   llm-fetch-models inkling    # or only some, by llama-swap name
#
# The `*-lamq` entries run LookAtMyQuant packs (./lamq.nix) instead of
# llama.cpp: custom trellis quantizations that keep the whole model in VRAM,
# where the GGUF Qwen4 has to leave most experts in RAM. The largest tiers that
# fit the 16 GB RTX 4080 next to the KV cache:
#   Qwen4-35B-A3B   14.0 GB (15.7 GB peak with its MTP head; 18.6 GB does not fit)
#   Inkling-2-Mini  12.8 GB (the top tier)
#
# No --n-gpu-layers / --n-cpu-moe anywhere: llama.cpp's --fit (default on)
# puts as much as fits into the VRAM that is free at load time and leaves the
# remaining MoE experts in RAM. Only the context size is fixed per entry.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  modelDir = "/var/lib/llm-models";

  # GGUF files by llama-swap name: HF repo + file name.
  files = {
    inkling-fast = {
      repo = "unsloth/Inkling-2-Mini-GGUF";
      file = "Inkling-2-Mini-UD-Q3_K_XL.gguf"; # 13.6 GB, fits the GPU entirely
    };
    inkling = {
      repo = "unsloth/Inkling-2-Mini-GGUF";
      file = "Inkling-2-Mini-UD-Q4_K_XL.gguf"; # 17.6 GB, Unsloth's recommendation
    };
    qwen4 = {
      repo = "bartowski/Qwen4-35B-A3B-GGUF";
      file = "Qwen4-35B-A3B-IQ4_XS.gguf"; # 32.2 GB
    };
  };

  # LookAtMyQuant packs by llama-swap name: HF repos, each downloaded whole
  # into ${modelDir}/lamq/<repo name>. The first repo is the model.
  packs = {
    qwen4-lamq = [
      "shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-14.0GB" # 21.9 GB on disk
      "shinmegamiboson/Qwen4-35B-A3B-LookAtMyQuant-mtp" # 374 MB MTP draft head
    ];
    inkling-lamq = [
      "shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-12.8GB"
    ];
  };
  packDir = repo: "${modelDir}/lamq/${baseNameOf repo}";

  llama-server = lib.getExe' pkgs.llama-cpp "llama-server";
  lamqPkg = pkgs.callPackage ./lamq.nix { };
  lamq = lib.getExe lamqPkg;

  serve =
    model: ctx: extraArgs:
    lib.concatStringsSep " " (
      [
        llama-server
        "--port \${PORT}"
        "--model ${modelDir}/${files.${model}.file}"
        "--ctx-size ${toString ctx}"
        "--jinja"
      ]
      ++ extraArgs
    );

  # lamq serve: OpenAI-compatible, loopback only (llama-swap proxies it).
  # --global-kv auto (the default) shrinks the KV cache to q8/q4 or moves it
  # to host RAM when the context does not fit the VRAM left over.
  serveLamq =
    model: ctx: extraArgs:
    lib.concatStringsSep " " (
      [
        lamq
        "serve"
        (packDir (lib.head packs.${model}))
        "--device cuda"
        "--port \${PORT}"
        "--context ${toString ctx}"
        "--max-tokens ${toString (lib.min 32768 (ctx / 2))}"
      ]
      ++ extraArgs
    );
  # The service runs as a DynamicUser with only its cache directory writable:
  # Triton/Inductor kernel caches go there, and the Hub is never asked.
  lamqEnv = [
    "HOME=/var/cache/llama-swap"
    "XDG_CACHE_HOME=/var/cache/llama-swap"
    "TRITON_CACHE_DIR=/var/cache/llama-swap/triton"
    "TORCHINDUCTOR_CACHE_DIR=/var/cache/llama-swap/inductor"
    "TRITON_DEFAULT_FP_FUSION=1"
    "HF_HUB_OFFLINE=1"
    # There is no table measured on a 4080, so lamq takes the nearest Ada card
    # by SM count, the L4. Its 128x64 prefill tiles need 100 KiB of shared
    # memory for Qwen4's rtr5 layers under nixpkgs' Triton 3.9; Ada allows
    # 99 KiB. The 4090 table (64x64, same architecture and limits) works.
    "LAMQ_TUNING=${lamqPkg}/${pkgs.python3.sitePackages}/runtime_cuda/inkling/tuning/nvidia-geforce-rtx-4090_sm89_128sm.json"
  ];

  # Qwen's recommended sampling (model card), plus the MTP head shipped in
  # the GGUF for speculative decoding.
  qwen4Thinking = [
    "--temp 1.0"
    "--top-p 0.95"
    "--top-k 20"
    "--min-p 0.0"
    "--spec-type draft-mtp"
  ];
  qwen4Instant = [
    "--reasoning-effort off"
    "--temp 0.7"
    "--top-p 0.8"
    "--top-k 20"
    "--min-p 0.0"
    "--presence-penalty 1.5"
    "--spec-type draft-mtp"
  ];

  # Inkling always reasons: its template only adds a "Thinking effort level"
  # hint, so --reasoning off and enable_thinking=false change nothing, and
  # --reasoning-budget 0 breaks the answer. Lowest effort plus a hard budget
  # keeps it to a few hundred tokens per call.
  inklingLowThink = [
    "--reasoning-effort none"
    "--reasoning-budget 256"
  ];

  # Every model comes in two llama-swap entries: `<name>` with thinking (the
  # template's default) and `<name>-nothink` / `<name>-lowthink` with as
  # little thinking as the model allows. `reasoning` tells clients (omp)
  # whether they may switch thinking on and off themselves.
  entry = model: ctx: args: reasoning: {
    inherit ctx reasoning;
    cmd = serve model ctx args;
  };
  lamqEntry = model: ctx: args: reasoning: {
    inherit ctx reasoning;
    cmd = serveLamq model ctx args;
    env = lamqEnv;
  };
  # omp's catalog gives Qwen4 the effort levels low/medium/xhigh, but the chat
  # template accepts low/high/xhigh and answers "medium" with a 400.
  qwen4Compat.reasoningEffortMap.medium = "high";
  qwen4Pair = model: ctx: {
    ${model} = entry model ctx qwen4Thinking true // {
      compat = qwen4Compat;
    };
    "${model}-nothink" = entry model ctx qwen4Instant false // {
      compat = qwen4Compat;
    };
  };
  inklingPair = model: ctx: {
    ${model} = entry model ctx [ ] true;
    "${model}-lowthink" = entry model ctx inklingLowThink false;
  };

  # Same sampling as the GGUF Qwen4 (no presence penalty in lamq), with the
  # MTP head passed explicitly so nothing is looked up on the Hub.
  qwen4LamqThinking = [
    "--drafter ${packDir (lib.elemAt packs.qwen4-lamq 1)}"
    "--temp 1.0"
    "--top-p 0.95"
    "--top-k 20"
  ];
  qwen4LamqInstant = [
    "--drafter ${packDir (lib.elemAt packs.qwen4-lamq 1)}"
    "--no-thinking"
    "--temp 0.7"
    "--top-p 0.8"
    "--top-k 20"
  ];
  # Greedy: Inkling's CUDA engine uses a CUDA graph only for greedy decoding
  # (measured on the 4080: 81 tok/s greedy, 13 tok/s at --temp 0.8). A request
  # that sets a temperature still gets it, at the slow speed. The engine has
  # no top-p/top-k.
  inklingLamq = [ "--temp 0" ];
  inklingLamqLowThink = inklingLamq ++ [ "--reasoning-effort none" ];

  models = lib.mergeAttrsList [
    (inklingPair "inkling-fast" 32768)
    (inklingPair "inkling" 65536)
    (qwen4Pair "qwen4" 131072)
    {
      qwen4-lamq = lamqEntry "qwen4-lamq" 65536 qwen4LamqThinking true // {
        compat = qwen4Compat;
      };
      qwen4-lamq-nothink = lamqEntry "qwen4-lamq" 65536 qwen4LamqInstant false // {
        compat = qwen4Compat;
      };
      inkling-lamq = lamqEntry "inkling-lamq" 65536 inklingLamq true;
      inkling-lamq-lowthink = lamqEntry "inkling-lamq" 65536 inklingLamqLowThink false;
    }
  ];

  # oh-my-pi (`omp`) against llama-swap on localhost. omp reads providers only
  # from <agent dir>/models.yml, so the wrapper runs it in its own profile
  # (~/.omp/profiles/llama-swap) and links the generated file there; the
  # normal ~/.omp/agent setup stays untouched.
  yaml = pkgs.formats.yaml { };
  ompProvider = "llama-swap";
  ompModels = yaml.generate "omp-models.yml" {
    providers.${ompProvider} = {
      type = "llama.cpp"; # llama-server behind the proxy: its thinking controls
      api = "openai-completions";
      auth = "none";
      baseUrl = "http://127.0.0.1:${toString config.services.llama-swap.port}/v1";
      models = lib.mapAttrsToList (
        name: m:
        {
          id = name;
          inherit name;
          inherit (m) reasoning;
          input = [ "text" ];
          contextWindow = m.ctx;
          maxTokens = lib.min 32768 (m.ctx / 2);
          cost = {
            input = 0;
            output = 0;
            cacheRead = 0;
            cacheWrite = 0;
          };
        }
        // lib.optionalAttrs (m ? compat) { inherit (m) compat; }
      ) models;
    };
  };
  ompSettings = yaml.generate "omp-config.yml" {
    # llama-swap holds one model at a time. smol/slow/tiny/memory fall back to
    # default when unset, so background work does not evict the chat model.
    modelRoles.default = "${ompProvider}/qwen4";
    # The implicit llama.cpp provider would probe :8080, i.e. llama-swap again.
    disabledProviders = [ "llama.cpp" ];
  };
  ompLocal = pkgs.writeShellApplication {
    name = "omp-local";
    # Prepended to PATH: omp's tools and the shells it spawns find python3.
    runtimeInputs = [ pkgs.python3 ];
    text = /* bash */ ''
      export OMP_PROFILE=''${OMP_PROFILE:-${ompProvider}}
      dir=$HOME/.omp/profiles/$OMP_PROFILE/agent
      mkdir -p "$dir"
      ln -sfn ${ompModels} "$dir/models.yml"
      export PI_CONFIG_FILES=${ompSettings}''${PI_CONFIG_FILES:+:$PI_CONFIG_FILES}
      exec ${lib.getExe pkgs.omp} "$@"
    '';
  };

  fetchModels = pkgs.writeShellApplication {
    name = "llm-fetch-models";
    runtimeInputs = [
      pkgs.curl
      pkgs.python3Packages.huggingface-hub # hf
    ];
    text = /* bash */ ''
      declare -A url pack
      ${lib.concatStrings (
        lib.mapAttrsToList (name: f: ''
          url[${name}]="https://huggingface.co/${f.repo}/resolve/main/${f.file}"
        '') files
      )}
      ${lib.concatStrings (
        lib.mapAttrsToList (name: repos: ''
          pack[${name}]="${toString repos}"
        '') packs
      )}
      names=("$@")
      [ ''${#names[@]} -eq 0 ] && names=("''${!url[@]}" "''${!pack[@]}")
      for name in "''${names[@]}"; do
        if [ -n "''${pack[$name]:-}" ]; then
          # hf skips files it already has and resumes partial ones.
          for repo in ''${pack[$name]}; do
            echo "fetching $name: $repo"
            hf download "$repo" --local-dir "${modelDir}/lamq/''${repo##*/}"
          done
          continue
        fi
        u=''${url[$name]:?unknown model: $name (known: ''${!url[*]} ''${!pack[*]})}
        out=${modelDir}/''${u##*/}
        if [ -e "$out" ]; then echo "have $out"; continue; fi
        echo "fetching $name -> $out"
        curl --fail --location --continue-at - --output "$out.part" "$u"
        mv "$out.part" "$out"
      done
    '';
  };
in
{
  systemd.tmpfiles.rules = [ "d ${modelDir} 0755 tfc users - -" ];

  environment.systemPackages = [
    fetchModels
    ompLocal
    pkgs.llama-cpp # llama-cli, llama-bench for experiments next to the service
  ];

  services.llama-swap = {
    enable = true;
    listenAddress = "0.0.0.0";
    settings = {
      # Loading 30+ GB from disk into VRAM/RAM takes a while.
      healthCheckTimeout = 600;
      models = lib.mapAttrs (
        _: m:
        {
          inherit (m) cmd;
          ttl = 1800; # unload after 30 min idle, so games get the VRAM back
        }
        // lib.optionalAttrs (m ? env) { inherit (m) env; }
      ) models;
    };
  };

  # systemd mounts a DynamicUser's CacheDirectory noexec. Triton and Inductor
  # (lamq) compile small .so launchers into it and dlopen them, which fails
  # with "failed to map segment from shared object" unless it is executable.
  systemd.services.llama-swap.serviceConfig.ExecPaths = [ "/var/cache/llama-swap" ];

  # Reachable from the LAN and the tailnet. No authentication: anyone on
  # either network can use (and load/unload) the models.
  networking.firewall.allowedTCPPorts = [ config.services.llama-swap.port ];
}
