{ lib, pkgs, ... }:

with pkgs;
{
  services.llama-cpp = {
    enable = true;
    package = unstable.llama-cpp.override { cudaSupport = true; };
    openFirewall = false; # loopback only, see host below

    host = "127.0.0.1";
    port = 8767;

    # The stable nixpkgs pin still exposes the extraFlags API (the
    # settings-based API exists only in nixpkgs-unstable for now), so the
    # flags are passed verbatim here. First start downloads UD-IQ2_XXS
    # (split GGUF, ~24 GB) and the mmproj file into LLAMA_CACHE
    # (/var/cache/llama-cpp).
    #
    # 35B-A3B MoE on a 4 GB GTX 1650: dense layers on GPU, experts and
    # per-layer embeddings on CPU, tensors paged in lazily via mmap so
    # the model is not fully resident in the 22 GB of RAM.
    extraFlags = [
      "-hf" "unsloth/Qwen4-35B-A3B-GGUF:UD-IQ2_XXS"
      "-ngl" "99"
      "-cmoe"
      "-ot" "per_layer_token_embd=CPU"
      "--load-mode" "mmap"
      "--lazy-mode" "on"
      "-fa" "on"
      "-ctk" "q4_0"
      "-ctv" "q4_0"
      "-c" "8192"
      "-b" "512"
      "-ub" "512"
      "-t" "8"
      "--reasoning" "off"
      "--temp" "0.7"
      "--top-p" "0.8"
      "--top-k" "20"
      "--min-p" "0.01"
      "--presence-penalty" "1.5"
    ];
  };

  # NVIDIA PRIME offload (hybrid graphics: AMD iGPU + NVIDIA dGPU),
  # same variables as ollama.nix.
  # CUDA initialization fails inside the upstream unit's user namespace
  # ("failed to initialize CUDA: system has unsupported display driver /
  # cuda driver combination", observed in the service journal while the
  # same binary works from a shell). DynamicUser stays on; only the
  # namespace goes.
  systemd.services.llama-cpp.serviceConfig.PrivateUsers = lib.mkForce false;

  systemd.services.llama-cpp.environment = {
    __NV_PRIME_RENDER_OFFLOAD = "1";
    __NV_PRIME_RENDER_OFFLOAD_DESTINATION = "nvidia";
    __GLX_VENDOR_LIBRARY_NAME = "nvidia";
    LD_LIBRARY_PATH = "/run/opengl-driver/lib:/run/opengl-driver-32/lib";
  };
}
