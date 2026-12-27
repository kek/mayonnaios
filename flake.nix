{
  description = "Build environment for MayonnaiOS on NixOS";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs = { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      beam = pkgs.beam.packages.erlang_29;

      # nixpkgs' gcc hardening rejects fwup's non-literal format strings, and
      # its tests create multi-gigabyte images.
      fwup = pkgs.fwup.overrideAttrs (old: {
        hardeningDisable = (old.hardeningDisable or [ ]) ++ [ "format" ];
        doCheck = false;
      });

      common = [
        beam.erlang
        beam.elixir_1_20
        fwup
        pkgs.squashfsTools
        pkgs.gnumake
        pkgs.gcc
        pkgs.pkg-config
        pkgs.git
        pkgs.openssh
      ];

      # scenic_driver_local asks pkg-config for --static although it links
      # dynamically. That needs a .pc file for every private dependency of GTK,
      # which nixpkgs does not propagate, so the host shell drops the flag.
      dynamicPkgConfig = pkgs.writeShellScriptBin "pkg-config" ''
        args=()
        for arg in "$@"; do
          [ "$arg" = --static ] || args+=("$arg")
        done
        exec ${pkgs.pkg-config}/bin/pkg-config "''${args[@]}"
      '';

      # Archives are compiled for one Erlang; keep them apart from ~/.mix.
      # They are installed from / because mix.exs needs nerves_bootstrap to load.
      setup = ''
        export MIX_HOME="$PWD/.nix-mix"
        if ! ls "$MIX_HOME"/archives/nerves_bootstrap-* >/dev/null 2>&1; then
          (cd / && mix local.hex --force && mix local.rebar --force &&
            mix archive.install hex nerves_bootstrap "~> 1.17" --force)
        fi
      '';

      # Firmware for one board. The Nerves system's host tools were built by
      # Buildroot for a conventional filesystem layout -- its escript, which
      # runs rebar3, wants a libstdc++ where the loader looks for one -- so this
      # cannot be a mkShell. The host's cairo and freetype are left out on
      # purpose: the driver must link the ones in the Nerves system.
      firmwareEnv = target: pkgs.buildFHSEnv {
        name = "mayonnaios-${target}";
        targetPkgs = p: common ++ (with p; [
          stdenv.cc.cc.lib zlib ncurses openssl
          libmd libb2 # fwup's, in a system built on another distro
          bash coreutils diffutils file findutils gawk gnugrep gnused patch
          bc cpio curl perl python3 rsync unzip wget which xz
        ]);
        profile = ''
          export MIX_TARGET=${target} SCENIC_LOCAL_TARGET=cairo-fb
          unset LD_LIBRARY_PATH
        '' + setup;
        # `nix run .#board -- cmd args` runs a command, without one a shell.
        runScript = pkgs.writeShellScript "mayonnaios-${target}-run" ''
          if [ $# -eq 0 ]; then exec bash; else exec "$@"; fi
        '';
      };
    in
    {
      devShells.${system} = {
        # Host development: `iex -S mix`, `mix test`, `mix docs`.
        default = pkgs.mkShell {
          packages = common;
          buildInputs = with pkgs; [ cairo freetype gtk3 libmnl systemdLibs ];
          shellHook = ''
            export PATH=${dynamicPkgConfig}/bin:$PATH
          '' + setup;
        };

        rg40xxv = (firmwareEnv "rg40xxv").env;
        rgsp = (firmwareEnv "rgsp").env;
      };

      packages.${system} = {
        rg40xxv = firmwareEnv "rg40xxv";
        rgsp = firmwareEnv "rgsp";
      };
    };
}
