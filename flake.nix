{
  description = "Bedlam: pooled microVM sandboxes for coding agents";

  inputs = {
    harbor-rs.url = "github:caniko/harbor-rs/d43ae828e6c33744f744b1d84df8e632c6cee4a9";
    nixpkgs.follows = "harbor-rs/nixpkgs";
    rust-overlay.follows = "harbor-rs/rust-overlay";
    crane.follows = "harbor-rs/crane";
    flake-parts.follows = "harbor-rs/flake-parts";
  };

  outputs = inputs @ {
    self,
    harbor-rs,
    nixpkgs,
    rust-overlay,
    flake-parts,
    ...
  }: let
    mkBuild = system: let
      pkgs = import nixpkgs {
        inherit system;
        overlays = [(import rust-overlay)];
      };
      toolchain = harbor-rs.lib.mkToolchain {inherit pkgs;};
      inherit (toolchain) craneLib rustToolchain;
      src = craneLib.cleanCargoSource ./.;
      commonArgs = {
        inherit src;
        strictDeps = true;
      };
      cargoArtifacts = craneLib.buildDepsOnly commonArgs;
      msbRuntime = import ./nix/msb.nix {inherit pkgs;};
      inherit (pkgs.stdenv.hostPlatform) isLinux;
      package = craneLib.buildPackage (commonArgs
        // {
          inherit cargoArtifacts;
          nativeBuildInputs = pkgs.lib.optional isLinux pkgs.makeWrapper;
          postInstall = pkgs.lib.optionalString isLinux ''
            wrapProgram $out/bin/bedlam \
              --set-default MSB_PATH ${msbRuntime.msb}/bin/msb \
              --set-default MSB_LIBKRUNFW_PATH ${msbRuntime.libkrunfw}/lib/libkrunfw.so.5.6.1
          '';
        });
    in {
      inherit pkgs toolchain craneLib rustToolchain src commonArgs cargoArtifacts msbRuntime isLinux package;
    };
  in
    flake-parts.lib.mkFlake {inherit inputs;} {
      imports = [flake-parts.flakeModules.partitions];
      systems = ["x86_64-linux" "aarch64-linux" "aarch64-darwin"];

      flake.homeModules.default = import ./nix/home-module.nix self;

      partitions.dev = {
        extraInputsFlake = ./dev;
        module = {inputs, ...}: {
          perSystem = {system, ...}: let
            b = mkBuild system;
            inherit (b) pkgs craneLib rustToolchain src commonArgs cargoArtifacts package;
            fmtToolchain = harbor-rs.lib.mkToolchain {
              inherit pkgs;
              toolchainProfile = "nightly";
            };
            treefmtEval = inputs.treefmt-nix.lib.evalModule pkgs (import ./nix/treefmt.nix {rustfmtPackage = fmtToolchain.rustToolchain;});
            pre-commit-check = inputs.git-hooks.lib.${system}.run {
              src = ./.;
              hooks = import ./nix/pre-commit.nix {
                inherit pkgs;
                treefmtWrapper = treefmtEval.config.build.wrapper;
                inherit rustToolchain;
              };
            };
          in {
            formatter = treefmtEval.config.build.wrapper;
            checks = {
              default = package;
              formatting = treefmtEval.config.build.check self;
              clippy = craneLib.cargoClippy (commonArgs
                // {
                  inherit cargoArtifacts;
                  cargoClippyExtraArgs = "--all-targets --all-features -- --deny warnings";
                });
              fmt = craneLib.cargoFmt {inherit src;};
              home-module = import ./nix/home-module-test.nix {
                inherit pkgs;
                module = self.homeModules.default;
              };
            };
            devShells.default = craneLib.devShell {
              checks = self.checks.${system};
              packages = with pkgs;
                [
                  treefmtEval.config.build.wrapper
                  cargo-audit
                  cargo-deny
                  cargo-llvm-cov
                  cargo-nextest
                  jq
                  pre-commit
                  rust-analyzer
                  taplo
                ]
                ++ pre-commit-check.enabledPackages;
              inherit (pre-commit-check) shellHook;
            };
          };
        };
      };
      partitionedAttrs = {
        devShells = "dev";
        checks = "dev";
        formatter = "dev";
      };

      perSystem = {system, ...}: let
        b = mkBuild system;
        inherit (b) pkgs rustToolchain msbRuntime isLinux package;
      in {
        packages =
          {
            default = package;
          }
          // pkgs.lib.optionalAttrs isLinux {
            inherit (msbRuntime) msb libkrunfw agentd;
          };

        apps.local-check-fast = {
          type = "app";
          program = let
            script = pkgs.writeShellApplication {
              name = "local-check-fast";
              runtimeInputs = with pkgs; [
                cargo-deny
                git
                jq
                rustToolchain
              ];
              text = ''
                set -euo pipefail
                cargo test --workspace --all-features
                cargo clippy --workspace --all-targets --all-features -- --deny warnings
                cargo deny check bans licenses sources
              '';
            };
          in "${script}/bin/local-check-fast";
          meta.description = "Run fast local validation checks";
        };
      };
    };
}
