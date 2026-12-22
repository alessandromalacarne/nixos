{
  description = "System Creator Flake";
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.05";
    home-manager = {
      url = "github:nix-community/home-manager";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixpkgs-unstable";
    nix-flatpak.url = "github:gmodena/nix-flatpak/?ref=main";
    oskars-dotfiles = {
      url = "github:oskardotglobal/.dotfiles/nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    spicetify-nix.url = "github:Gerg-L/spicetify-nix";
    sops-nix = {
      url = "github:Mic92/sops-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ai-jail.url = "github:akitaonrails/ai-jail";
    ai-memory = {
      url = "github:akitaonrails/ai-memory";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    ai-usagebar = {
      url = "github:akitaonrails/ai-usagebar";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    llm-agents.url = "github:numtide/llm-agents.nix";
    # Official OpenChamber flake: provides the Electron desktop build
    # (`packages.openchamber-desktop`) that llm-agents does not ship. Its own
    # nixpkgs/opencode pins stay unfollowed — the desktop asserts its pinned
    # Electron major against its nixpkgs, which stable may not carry yet.
    openchamber.url = "github:openchamber/openchamber";
    antigravity-nix = {
      url = "github:jacopone/antigravity-nix";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nvf = {
      url = "github:NotAShelf/nvf";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    noctalia = {
      url = "github:noctalia-dev/noctalia";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    niri-flake.url = "github:sodiboo/niri-flake";
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs =
    { self, nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      unstable = import inputs.nixpkgs-unstable {
        inherit system;
        config.allowUnfree = true;
      };

      pkgs = import nixpkgs {
        inherit system;
        config.allowUnfree = true;
        overlays = [
          inputs.oskars-dotfiles.overlays.spotx
          inputs.niri-flake.overlays.niri
          (final: prev: {
            unstable = unstable;
          })
          # fpdf2's test_image_with_explicit_dimensions compares a
          # rendered-image hash that differs across system library
          # versions; disable its checks so the build is reproducible.
          (final: prev: {
            python3Packages = prev.python3Packages // {
              fpdf2 = prev.python3Packages.fpdf2.overrideAttrs (_: {
                doCheck = false;
                doInstallCheck = false;
              });
            };
          })
        ];
      };
    in
    {
      packages.${system} = {
        rekey-users-secrets = pkgs.writeShellApplication {
          name = "rekey-users-secrets";
          runtimeInputs = [
            pkgs.git
            pkgs.sops
          ];
          text = ''
            set -euo pipefail

            repo_root="$(git rev-parse --show-toplevel)"
            source_file="$repo_root/secrets/users.yaml"
            target_file="$repo_root/secrets/users.yaml.sops"

            if [ ! -f "$source_file" ]; then
              echo "missing plaintext source: $source_file" >&2
              exit 1
            fi

            tmp_file="$(mktemp)"
            trap 'rm -f "$tmp_file"' EXIT

            sops --encrypt \
              --input-type yaml \
              --output-type yaml \
              "$source_file" > "$tmp_file"

            mv "$tmp_file" "$target_file"
            echo "wrote $target_file"
          '';
        };

        rekey-services-secrets = pkgs.writeShellApplication {
          name = "rekey-services-secrets";
          runtimeInputs = [
            pkgs.git
            pkgs.sops
          ];
          text = ''
            set -euo pipefail

            repo_root="$(git rev-parse --show-toplevel)"
            source_file="$repo_root/secrets/services.yaml"
            target_file="$repo_root/secrets/services.yaml.sops"

            if [ ! -f "$source_file" ]; then
              echo "missing plaintext source: $source_file" >&2
              exit 1
            fi

            tmp_file="$(mktemp)"
            trap 'rm -f "$tmp_file"' EXIT

            sops --encrypt \
              --input-type yaml \
              --output-type yaml \
              "$source_file" > "$tmp_file"

            mv "$tmp_file" "$target_file"
            echo "wrote $target_file"
          '';
        };
      };

      apps.${system} = {
        rekey-users-secrets = {
          type = "app";
          program = "${self.packages.${system}.rekey-users-secrets}/bin/rekey-users-secrets";
        };
        rekey-services-secrets = {
          type = "app";
          program = "${self.packages.${system}.rekey-services-secrets}/bin/rekey-services-secrets";
        };
      };

      nixosConfigurations.nixos = nixpkgs.lib.nixosSystem {
        inherit system;

        specialArgs = {
          inherit unstable inputs;
        };

        modules = [
          ./configuration.nix
          inputs.nix-flatpak.nixosModules.nix-flatpak
          inputs.home-manager.nixosModules.home-manager
          inputs.sops-nix.nixosModules.sops
          inputs.niri-flake.nixosModules.niri
          inputs.ai-memory.nixosModules.default
          inputs.disko.nixosModules.disko

          {
            nixpkgs.config.allowUnfree = true;
            nixpkgs.config.permittedInsecurePackages = [
              "electron-33.4.11"
              "electron-36.9.5"
              # virtchd (libvirt's Cloud Hypervisor daemon) pulls in
              # cloud-hypervisor, flagged insecure in newer nixpkgs
              # (GHSA-v7p5-939x-236r: guest-triggered QCOW2 corruption).
              # No Cloud Hypervisor guests are run here, so accept it
              # rather than block the whole system build.
              "cloud-hypervisor-53.1"
            ];
            nixpkgs.overlays = [
              inputs.oskars-dotfiles.overlays.spotx
              inputs.niri-flake.overlays.niri
              (final: prev: {
                unstable = unstable;
              })
              (final: prev: {
                python3Packages = prev.python3Packages // {
                  fpdf2 = prev.python3Packages.fpdf2.overrideAttrs (_: {
                    doCheck = false;
                    doInstallCheck = false;
                  });
                };
              })
            ];

            home-manager.useGlobalPkgs = true;
            home-manager.useUserPackages = true;
            home-manager.extraSpecialArgs = { inherit unstable inputs; };

            # Colliding plain files (pre-Home-Manager dotfiles) abort
            # activation before it writes anything, links included; move
            # them to <name>.hm-backup instead of failing.
            home-manager.backupFileExtension = "hm-backup";

            # Keep all intended users wired into Home Manager. Evaluation
            # requires read access to each referenced /home path.
            home-manager.users = {
              "alsoasnerd" = import ./user/alsoasnerd/home.nix;
              # "dmyna" = import /home/dmyna/.config/home-manager/home.nix;
              # "dummy" = import /home/dummy/.config/home-manager/home.nix;
              #   /home/dummy does not exist, so this import aborts evaluation
              #   of the whole system before any other user is reached.
            };
          }
        ];
      };
    };
}
