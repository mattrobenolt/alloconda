{
  description = "🐍🦎";

  inputs = {
    nixpkgs.url = "github:nixos/nixpkgs/nixos-unstable";
    flake-parts.follows = "baskingspot/flake-parts";
    baskingspot = {
      url = "github:baskingspot/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    inputs@{ flake-parts, ... }:
    flake-parts.lib.mkFlake { inherit inputs; } {
      # The Zig toolchain is read from build.zig.zon: minimum_zig_version
      # selects the release line. The docs module only contributes docgen to
      # the default shell, since it pins a different wrangler.
      imports = with inputs.baskingspot.flakeModules; [
        base
        docs
        shed
        (zig.fromBuildZon ./build.zig.zon)
      ];

      perSystem =
        { pkgs, config, ... }:
        let
          wrangler = pkgs.writeShellScriptBin "wrangler" ''
            exec ${pkgs.bun}/bin/bunx --bun wrangler@4.177.0 "$@"
          '';
        in
        {
          devShells.default = pkgs.mkShell {
            LD_LIBRARY_PATH = pkgs.lib.makeLibraryPath [ pkgs.stdenv.cc.cc ];
            inputsFrom = [
              config.devShells.base
              config.devShells.shed
              config.devShells.zig
            ];

            packages = [
              config.packages.docgen
            ]
            ++ (with pkgs; [
              bun
              mdbook
              pkg-config
              python315
              uv
              wrangler
            ]);

            env = {
              UV_PYTHON = "${pkgs.python315}/bin/python3";
            };
          };
        };
    };
}
