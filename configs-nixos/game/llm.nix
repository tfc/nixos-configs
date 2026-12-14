# Local LLM playground: llama-swap in front of CUDA llama.cpp, one model loaded
# at a time. Web UI and OpenAI-compatible API on :8080 (localhost + tailnet).
#
# The GGUF files are not in the Nix store; fetch them once (as tfc) with
#   llm-fetch-models            # all of them, ~125 GB
#   llm-fetch-models inkling    # or only some, by llama-swap name
#
# Measured on the RTX 4080 with a 30k-token prompt (prompt processing /
# generation): qwen4 at 96k context 1,682 / 104 tok/s, qwen38 1,810 / 77.
# Rejected: Qwen4 as bartowski IQ4_XS with experts in RAM (717 / 64) and as a
# LookAtMyQuant pack (~370 / 62, CUDA OOM past ~50k tokens); vLLM and Ollama
# do not fit these models into 16 GB VRAM + 32 GB RAM.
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

  # GGUF files by llama-swap name: HF repo + file name (a path in the repo; it
  # is stored under its base name), plus an optional n-gram table (`ple`).
  files = {
    inkling-fast = {
      repo = "unsloth/Inkling-2-Mini-GGUF";
      file = "Inkling-2-Mini-UD-Q3_K_XL.gguf"; # 13.6 GB, fits the GPU entirely
    };
    inkling = {
      repo = "unsloth/Inkling-2-Mini-GGUF";
      file = "Inkling-2-Mini-UD-Q4_K_XL.gguf"; # 17.6 GB, Unsloth's recommendation
    };
    # ISTA's GSQ-RCO 3.25 bpw: 14.0 GB on the GPU, same quality as BF16 on
    # their five-task average. The token embedding (1 GB) stays in RAM; the
    # n-gram table (20.5B parameters) is read from the SSD by mmap, one row
    # per token, so neither takes VRAM. The table is the same for every build.
    qwen4 = {
      repo = "ISTA-DASLab/Qwen4-35B-A3B-GSQ-RCO-GGUF";
      file = "Qwen4-35B-A3B-GSQ-RCO-IQ3_XXS-00001-of-00002.gguf"; # 15.5 GB
      ple = "ngram/Qwen4-35B-A3B-ngram-BF16.gguf"; # 41 GB, on the SSD only
    };
    # Dense 27B; ISTA's GSQ-RCO 3.5 bpw, about BF16 quality on their evals.
    # The -mtp build carries the MTP head for speculative decoding.
    qwen38 = {
      repo = "ISTA-DASLab/Qwen3.8-27B-GSQ-RCO-GGUF";
      file = "Qwen3.8-27B-GSQ-RCO-IQ3_S-mtp.gguf"; # 12.1 GB, fits the GPU entirely
    };
  };

  llama-server = lib.getExe' pkgs.llama-cpp "llama-server";

  serve =
    model: ctx: extraArgs:
    lib.concatStringsSep " " (
      [
        llama-server
        "--port \${PORT}"
        "--model ${modelDir}/${baseNameOf files.${model}.file}"
        "--ctx-size ${toString ctx}"
        "--jinja"
      ]
      ++ lib.optional (files.${model} ? ple) "--ple ${modelDir}/${baseNameOf files.${model}.ple}"
      ++ extraArgs
    );

  # Qwen's recommended sampling (model card), plus the MTP head shipped in
  # the GGUF for speculative decoding, drafting 3 tokens as ISTA suggests
  # (about half are accepted).
  qwen4Common = [
    "--spec-type draft-mtp"
    "--spec-draft-n-max 3"
  ];
  qwen4Thinking = qwen4Common ++ [
    "--temp 1.0"
    "--top-p 0.95"
    "--top-k 20"
    "--min-p 0.0"
  ];
  # --reasoning-effort off makes Qwen4's template fail with "Conflicting
  # thinking settings"; --reasoning off sets enable_thinking=false instead.
  # A request that still sends reasoning_effort gets the same error, but
  # omp sends none to an entry with reasoning = false.
  qwen4Instant = qwen4Common ++ [
    "--reasoning off"
    "--temp 0.7"
    "--top-p 0.8"
    "--top-k 20"
    "--min-p 0.0"
    "--presence-penalty 1.5"
  ];

  # Qwen3.8 uses the same recommended sampling as Qwen4. Being dense, its
  # KV cache is far larger: at 64k context it fits the 16 GB next to the
  # weights only at q8_0 (15.2 GB in total). Its template accepts only the
  # efforts xhigh/medium/low, so thinking is switched off with --reasoning.
  # Measured on the 4080, 30k-token prompt: 1,810 tok/s prompt processing,
  # 77 tok/s generation (99 on short prompts), MTP acceptance ~67%.
  qwen38Common = [
    "--cache-type-k q8_0"
    "--cache-type-v q8_0"
    "--spec-type draft-mtp"
  ];
  qwen38Thinking = qwen38Common ++ [
    "--temp 1.0"
    "--top-p 0.95"
    "--top-k 20"
    "--min-p 0.0"
  ];
  qwen38Instant = qwen38Common ++ [
    "--reasoning off"
    "--temp 0.7"
    "--top-p 0.8"
    "--top-k 20"
    "--min-p 0.0"
    "--presence-penalty 1.5"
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
  # omp's catalog gives Qwen4 the effort levels low/medium/xhigh, but the chat
  # template accepts low/high/xhigh and answers "medium" with a 400.
  qwen4Compat.reasoningEffortMap.medium = "high";
  # Qwen3.8's template accepts xhigh/medium/low only.
  qwen38Compat.reasoningEffortMap = {
    minimal = "low";
    high = "xhigh";
  };
  qwen38Pair = model: ctx: {
    ${model} = entry model ctx qwen38Thinking true // {
      compat = qwen38Compat;
    };
    "${model}-nothink" = entry model ctx qwen38Instant false // {
      compat = qwen38Compat;
    };
  };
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

  models = lib.mergeAttrsList [
    (inklingPair "inkling-fast" 32768)
    (inklingPair "inkling" 65536)
    # 64k keeps every expert on the GPU (2,076 / 107 tok/s); omp's prompts
    # reach 53k, so 96k, where --fit moves a few experts to RAM, is worth
    # the 20% (prefix caching spares most of the prompt on later turns).
    (qwen4Pair "qwen4" 98304)
    (qwen38Pair "qwen38" 65536)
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
    runtimeInputs = [ pkgs.curl ];
    text = /* bash */ ''
      declare -A urls
      ${lib.concatStrings (
        lib.mapAttrsToList (
          name: f:
          let
            url = path: "https://huggingface.co/${f.repo}/resolve/main/${path}";
          in
          ''
            urls[${name}]="${toString ([ (url f.file) ] ++ lib.optional (f ? ple) (url f.ple))}"
          ''
        ) files
      )}
      names=("$@")
      [ ''${#names[@]} -eq 0 ] && names=("''${!urls[@]}")
      for name in "''${names[@]}"; do
        list=''${urls[$name]:?unknown model: $name (known: ''${!urls[*]})}
        for u in $list; do
          out=${modelDir}/''${u##*/}
          if [ -e "$out" ]; then echo "have $out"; continue; fi
          echo "fetching $name -> $out"
          curl --fail --location --continue-at - --output "$out.part" "$u"
          mv "$out.part" "$out"
        done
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
      models = lib.mapAttrs (_: m: {
        inherit (m) cmd;
        ttl = 1800; # unload after 30 min idle, so games get the VRAM back
      }) models;
    };
  };

  # Reachable from the LAN and the tailnet. No authentication: anyone on
  # either network can use (and load/unload) the models.
  networking.firewall.allowedTCPPorts = [ config.services.llama-swap.port ];
}
