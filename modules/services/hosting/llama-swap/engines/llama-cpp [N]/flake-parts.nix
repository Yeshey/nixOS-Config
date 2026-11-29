{ ... }:
{
  # Track mainline llama.cpp so `nix flake update` pulls CUDA/Vulkan indexed-bias FA + MoE cache updates.
  flake-file.inputs.llama-cpp.url = "github:ggml-org/llama.cpp";
}
