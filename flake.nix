{
  description = "Development environment for Ulog Syncer";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { nixpkgs, ... }:
    let
      systems = [ "x86_64-linux" "aarch64-linux" ];
      forAllSystems = nixpkgs.lib.genAttrs systems;
    in
    {
      devShells = forAllSystems (system:
        let
          pkgs = import nixpkgs { inherit system; };
          runtimeLibraries = with pkgs; [ glfw mpv libglvnd ];
        in
        {
          default = assert pkgs.zig.version == "0.16.0";
            pkgs.mkShell {
              packages = with pkgs; [ zig pkg-config git gdb lldb ffmpeg-headless ];
              buildInputs = runtimeLibraries;

              # Zig does not use the Nix compiler wrapper's runtime search paths.
              # Keep the libraries available to the executable and debuggers too.
              shellHook = ''
                export LD_LIBRARY_PATH="${pkgs.lib.makeLibraryPath runtimeLibraries}''${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
              '';
            };
        });
    };
}
