# Local LLM playground: llama-swap in front of CUDA llama.cpp, one model loaded
# at a time. Web UI and OpenAI-compatible API on :8080 (localhost + tailnet).
#
# The GGUF files are not in the Nix store; fetch them once (as tfc) with
#   llm-fetch-models            # all of them, ~125 GB
#   llm-fetch-models inkling    # or only some, by llama-swap name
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
    inkling-q8 = {
      repo = "unsloth/Inkling-2-Mini-GGUF";
      file = "Inkling-2-Mini-UD-Q8_K_XL.gguf"; # 22.9 GB, quality reference
    };
    qwen4 = {
      repo = "bartowski/Qwen4-35B-A3B-GGUF";
      file = "Qwen4-35B-A3B-IQ4_XS.gguf"; # 32.2 GB
    };
    qwen4-q4km = {
      repo = "bartowski/Qwen4-35B-A3B-GGUF";
      file = "Qwen4-35B-A3B-Q4_K_M.gguf"; # 37.3 GB, tight on 32 GB RAM
    };
  };

  llama-server = lib.getExe' pkgs.llama-cpp "llama-server";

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
  # little thinking as the model allows.
  entry = model: ctx: args: {
    cmd = serve model ctx args;
    ttl = 1800; # unload after 30 min idle, so games get the VRAM back
  };
  qwen4Pair = model: ctx: {
    ${model} = entry model ctx qwen4Thinking;
    "${model}-nothink" = entry model ctx qwen4Instant;
  };
  inklingPair = model: ctx: {
    ${model} = entry model ctx [ ];
    "${model}-lowthink" = entry model ctx inklingLowThink;
  };

  fetchModels = pkgs.writeShellApplication {
    name = "llm-fetch-models";
    runtimeInputs = [ pkgs.curl ];
    text = /* bash */ ''
      declare -A url
      ${lib.concatStrings (
        lib.mapAttrsToList (name: f: ''
          url[${name}]="https://huggingface.co/${f.repo}/resolve/main/${f.file}"
        '') files
      )}
      names=("$@")
      [ ''${#names[@]} -eq 0 ] && names=("''${!url[@]}")
      for name in "''${names[@]}"; do
        u=''${url[$name]:?unknown model: $name (known: ''${!url[*]})}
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
    pkgs.llama-cpp # llama-cli, llama-bench for experiments next to the service
  ];

  services.llama-swap = {
    enable = true;
    listenAddress = "0.0.0.0";
    settings = {
      # Loading 30+ GB from disk into VRAM/RAM takes a while.
      healthCheckTimeout = 600;
      models = lib.mergeAttrsList [
        (inklingPair "inkling-fast" 32768)
        (inklingPair "inkling" 65536)
        (inklingPair "inkling-q8" 32768)
        (qwen4Pair "qwen4" 131072)
        (qwen4Pair "qwen4-q4km" 65536)
      ];
    };
  };

  # Reachable from the LAN and the tailnet. No authentication: anyone on
  # either network can use (and load/unload) the models.
  networking.firewall.allowedTCPPorts = [ config.services.llama-swap.port ];
}
