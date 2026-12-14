# LookAtMyQuant (`lamq`): runtime for its trellis-quantized Qwen4 and Inkling
# packs. Not on PyPI or in nixpkgs. Only the CUDA runtime is used here; the
# MLX parts are imported lazily and never touched on Linux.
{
  lib,
  python3Packages,
  fetchFromGitHub,
  gcc,
}:

python3Packages.buildPythonApplication {
  pname = "lookatmyquant";
  version = "0.8.4-unstable-2026-12-13";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "ShinMegamiBoson";
    repo = "lookatmyquant";
    rev = "aa7247bad105d4e4c97624fc9c8fba9004060bc7";
    hash = "sha256-243rMsxQ2BXx+0WTe4WEVJCvAGT9tmR+3EQNoZe6NDM=";
  };

  build-system = [ python3Packages.setuptools ];

  # The CUDA server generates one request at a time and answers any request
  # that arrives meanwhile with 503 "model is busy". Clients that send a
  # background request next to the main one (omp) then fail; wait for the
  # slot instead, as llama-server does.
  postPatch = ''
    substituteInPlace runtime_mlx/server.py \
      --replace-fail "if not generation.acquire(blocking=False):" "if not generation.acquire():"
  '';

  # The `cuda` extra pins torch 2.14 / transformers 5.16; nixpkgs is a little
  # newer. torch brings its own triton.
  dependencies = with python3Packages; [
    numpy
    pillow
    huggingface-hub
    torch
    transformers
    safetensors
    tokenizers
  ];

  # Triton (and torch.compile) build a small C launcher per kernel at run time.
  makeWrapperArgs = [
    "--prefix"
    "PATH"
    ":"
    (lib.makeBinPath [ gcc ])
  ];

  # The tests want model weights or a GPU.
  doCheck = false;
  pythonImportsCheck = [
    "runtime_cuda"
    "runtime_mlx.cli"
  ];

  meta = {
    description = "Trellis-quantized LLM runtime (CUDA part)";
    homepage = "https://github.com/ShinMegamiBoson/lookatmyquant";
    license = lib.licenses.mit;
    mainProgram = "lamq";
  };
}
