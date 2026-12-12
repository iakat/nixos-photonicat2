{
  description = "NixOS support for the Ariaboard Photonicat 2 (RK3576), built on Armbian's board support";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  # Prebuilt kernels, drivers and U-Boot (published by .github/workflows/build.yml).
  # Keep in sync with .github/cache-public-key and modules/photonicat2.nix.
  nixConfig = {
    extra-substituters = [ "https://iakat.github.io/nixos-photonicat2" ];
    extra-trusted-public-keys = [ "iakat-photonicat2-1:gQXiF6ErJk8QUE2J9ViOSou3C3zXZt2kZSFhSoc/eIo=" ];
  };

  outputs =
    { self, nixpkgs }:
    let
      inherit (nixpkgs) lib;

      # Machines that can build for the board: aarch64-linux natively,
      # x86_64-linux by cross-compiling.
      systems = [
        "aarch64-linux"
        "x86_64-linux"
      ];
      eachSystem = lib.genAttrs systems;

      # Packages that run on the build machine.
      nativePkgs = system: nixpkgs.legacyPackages.${system}.extend self.overlays.default;
      # Packages that run on the board, built on `system`.
      boardPkgs =
        system:
        import nixpkgs {
          localSystem = system;
          crossSystem = "aarch64-linux";
          overlays = [ self.overlays.default ];
        };

      # profile: "installer" (NixOS installer profile, user `nixos`) or
      # "example" (examples/full.nix: SSH, mDNS, every board feature).
      mkImageSystem =
        {
          buildSystem,
          kernel,
          target,
          profile ? "installer",
        }:
        lib.nixosSystem {
          modules = [
            self.nixosModules.image
            (
              { modulesPath, ... }:
              {
                imports =
                  {
                    installer = [ "${modulesPath}/profiles/installation-device.nix" ];
                    example = [ ./examples/full.nix ];
                  }
                  .${profile};
                nixpkgs.hostPlatform = "aarch64-linux";
                nixpkgs.buildPlatform = buildSystem;
                hardware.photonicat2 = {
                  inherit kernel;
                  image.target = target;
                  image.name = if profile == "example" then "nixos-photonicat2-example" else "nixos-photonicat2";
                };
              }
            )
          ];
        };

      variants = lib.cartesianProduct {
        kernel = [
          "lts"
          "latest"
        ];
        target = [
          "sd"
          "emmc"
        ];
        profile = [
          "installer"
          "example"
        ];
      };

      # sd-image-lts, example-emmc-image-latest, ...
      variantName =
        {
          kernel,
          target,
          profile,
        }:
        lib.optionalString (profile == "example") "example-" + "${target}-image-${kernel}";
    in
    {
      overlays.default = import ./overlay.nix;

      nixosModules = {
        default = self.nixosModules.photonicat2;
        photonicat2 = ./modules/photonicat2.nix;
        image = ./modules/image.nix;
        example = ./examples/full.nix;
      };

      # photonicat2-[example-]<sd|emmc>-image-<lts|latest>, plus `-cross`
      # variants that build on x86_64-linux.
      nixosConfigurations = lib.listToAttrs (
        lib.concatMap (
          buildSystem:
          map (
            v:
            lib.nameValuePair (
              "photonicat2-${variantName v}" + lib.optionalString (buildSystem != "aarch64-linux") "-cross"
            ) (mkImageSystem (v // { inherit buildSystem; }))
          ) variants
        ) systems
      );

      packages = eachSystem (
        system:
        let
          p = (boardPkgs system).photonicat2;
          images = lib.listToAttrs (
            map (
              v:
              lib.nameValuePair (variantName v)
                (mkImageSystem (v // { buildSystem = system; })).config.system.build.sdImage
            ) variants
          );
        in
        images
        // {
          default = p.uboot;
          inherit (p)
            uboot
            rk3576-blobs
            usb-hub-watchdog
            fm350
            flash-tools
            ;
          kernel-lts = p.linuxPackages_lts.kernel;
          kernel-latest = p.linuxPackages_latest.kernel;
          photonicat-pm-lts = p.linuxPackages_lts.photonicat-pm;
          photonicat-pm-latest = p.linuxPackages_latest.photonicat-pm;
          aic8800-usb-lts = p.linuxPackages_lts.aic8800-usb;
          aic8800-usb-latest = p.linuxPackages_latest.aic8800-usb;
        }
      );

      # `nix flake check` also evaluates every nixosConfiguration above.
      checks = eachSystem (
        system:
        let
          pkgs = boardPkgs system;
          native = nixpkgs.legacyPackages.${system};
          ours = pkgs.photonicat2.linuxPackages_latest.kernel.version;
          upstream = pkgs.linux_latest.version;
        in
        {
          lint =
            native.runCommand "photonicat2-lint"
              {
                nativeBuildInputs = [
                  native.deadnix
                  native.statix
                ];
              }
              ''
                cd ${self}
                deadnix --fail .
                statix check .
                touch $out
              '';

          # Red when nixpkgs ships a newer mainline series than we carry patches for.
          kernel-latest = pkgs.buildPackages.runCommand "photonicat2-kernel-latest" { } (
            if lib.versionOlder (lib.versions.majorMinor ours) (lib.versions.majorMinor upstream) then
              ''
                echo "nixpkgs linux_latest is ${upstream}, linuxPackages_latest is ${ours}:"
                echo "port patches/linux to the new series (see README)."
                exit 1
              ''
            else
              "touch $out"
          );
        }
        # Every driver linux-config.nix asks for (m or y) made it into .config.
        // lib.genAttrs' [ "lts" "latest" ] (
          k:
          let
            kernel = pkgs.photonicat2."linuxPackages_${k}".kernel;
            wanted = lib.filterAttrs (_: v: v.tristate or null != "n") (
              import ./pkgs/linux-config.nix {
                inherit lib;
                series = lib.versions.majorMinor kernel.version;
              }
            );
          in
          lib.nameValuePair "kernel-config-${k}" (
            pkgs.buildPackages.runCommand "photonicat2-kernel-config-${k}" { } ''
              missing=0
              ${lib.concatMapStrings (sym: ''
                grep -qE '^CONFIG_${sym}=(y|m)$' ${kernel.configfile} ||
                  { echo "missing: CONFIG_${sym}"; missing=1; }
              '') (builtins.attrNames wanted)}
              [ "$missing" = 0 ] && touch $out
            ''
          )
        )
      );

      # Host-side tools: run on your PC, not on the board.
      apps = eachSystem (system: {
        maskrom-flash = {
          type = "app";
          program = lib.getExe (nativePkgs system).photonicat2.maskrom-flash;
          meta.description = "Flash an image to the Photonicat 2 eMMC over USB (Maskrom mode)";
        };
      });

      devShells = eachSystem (
        system:
        let
          pkgs = nixpkgs.legacyPackages.${system};
        in
        {
          default = pkgs.mkShell {
            packages = with pkgs; [
              rkdeveloptool # USB flashing in Maskrom mode
              dtc
              ubootTools
              zstd
              act # run the GitHub workflows locally
              actionlint
              deadnix
              statix
            ];
          };
        }
      );

      formatter = eachSystem (system: nixpkgs.legacyPackages.${system}.nixfmt-tree);
    };
}
