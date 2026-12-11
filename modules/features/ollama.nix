# Local model server. Kept apart from nixos.llm (the LiteLLM gateway and
# Open WebUI) so a host can serve models without the gateway; nixos.llm
# imports this module, as Ollama is its only model source.
{
    flake.modules.nixos.ollama = { pkgs, ... }: {
        services.ollama = {
            enable = true;
            # In the context of GPU acceleration on NVIDIA hosts, facing
            # ollama-cuda being unfree and therefore absent from
            # cache.nixos.org (every update compiled it for all CUDA
            # architectures), we chose the Vulkan build, which is cached
            # and runs on any GPU vendor, accepting somewhat lower
            # throughput than CUDA, mostly on prompt processing. To go back
            # to CUDA without the build, use pkgs.ollama-cuda and add
            # https://cache.nixos-cuda.org as a substituter.
            # Chosen via package, not services.ollama.acceleration, which
            # nixpkgs deprecated in favour of the package variants.
            package = pkgs.ollama-vulkan;
        };
    };
}
