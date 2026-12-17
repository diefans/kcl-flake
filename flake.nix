{
  description = "KCL — kcl CLI (kcl-lang/cli), kcl-language-server and kcl-lib";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";
    kcl-src = {
      url = "github:kcl-lang/kcl/v0.13.4";
      flake = false;
    };
    cli = {
      url = "github:kcl-lang/cli/v0.13.3";
      flake = false;   # kcl-lang/cli is not a flake repo — use raw source
    };
  };

  outputs =
    { self, nixpkgs, kcl-src, cli }:
    let
      systems = [
        "x86_64-linux"
        "aarch64-linux"
      ];
      version = (builtins.fromTOML (builtins.readFile (kcl-src + "/Cargo.toml"))).workspace.package.version;
      goos = "linux";
      goarch = s: if s == "aarch64-linux" then "arm64" else "amd64";
      forAllSystems = f: nixpkgs.lib.genAttrs systems (system: f system);
    in
    {
      packages = forAllSystems (
        system:
        let
          pkgs = import nixpkgs { inherit system; };
          cliVersion = "0.13.3";
          # cli v0.13.3 ships go.mod pinned to kcl-lang.io/lib v0.13.2; the
          # patched cli-go.mod/cli-go.sum bump kcl-go and lib to v0.13.4 so the
          # CLI's loader token matches the repo-built 0.13.4 engine.
          libVersion = builtins.head (builtins.match ".*kcl-lang\\.io/lib v([0-9]+\\.[0-9]+\\.[0-9]+).*" (builtins.replaceStrings ["\n"] [" "] (builtins.readFile ./cli-go.mod)));
          cliSrc = pkgs.runCommand "kcl-cli-${cliVersion}-src" { } ''
            cp -r ${cli} $out
            chmod -R u+w $out
            cp ${./cli-go.mod} $out/go.mod
            cp ${./cli-go.sum} $out/go.sum
          '';
          src = kcl-src;
          # nixpkgs cargoBuildHook always passes `--target <triple>`, which would
          # put artifacts under target/<triple>/release/; keep a plain host build
          # so installPhase paths stay target/release/ (cold-safe single crate).
          buildPhase = ''
            runHook preBuild
            cargo build --release --offline $cargoBuildFlags
            runHook postBuild
          '';
          rustPkg =
            args:
            pkgs.rustPlatform.buildRustPackage (args
              // {
                inherit version src;
                cargoLock.lockFile = ./Cargo.lock;
                # Upstream kcl v0.13.4 ships no Cargo.lock; overlay the pinned
                # lock so cargo's source/vendor consistency check passes.
                postPatch = ''
                  cp ${./Cargo.lock} Cargo.lock
                '';
                nativeBuildInputs = [ pkgs.git ];
                doCheck = false;
                inherit buildPhase;
              });
          kcl-lib = rustPkg {
            pname = "kcl-lib";
            cargoBuildFlags = [ "-p" "kcl-lib" ];
            installPhase = ''
              runHook preInstall
              install -Dm755 target/release/libkcl.so $out/lib/libkcl.so
              runHook postInstall
            '';
          };
          kcl-language-server = rustPkg {
            pname = "kcl-language-server";
            cargoBuildFlags = [ "-p" "kcl-language-server" ];
            installPhase = ''
              runHook preInstall
              install -Dm755 target/release/kcl-language-server $out/bin/kcl-language-server
              runHook postInstall
            '';
          };
          kcl = pkgs.buildGoModule {
            pname = "kcl";
            inherit cliVersion;
            version = cliVersion;
            src = cliSrc;
            vendorHash = "sha256-DtzI/5kfd+XEdWcUZEfuUGBS41HvZxG775fEKdRdhH0=";
            subPackages = [ "cmd/kcl" ];
            nativeBuildInputs = [ pkgs.makeWrapper ];
            ldflags = [
              "-w -s"
              "-X=kcl-lang.io/cli/pkg/version.version=${cliVersion}"
            ];
            postFixup = ''
              wrapProgram $out/bin/kcl --run '
                KCL_LIB_HOME="''${XDG_CACHE_HOME:-$HOME/.cache}/kcl"
                mkdir -p "$KCL_LIB_HOME"
                cmp -s "$KCL_LIB_HOME/libkcl.so" ${kcl-lib}/lib/libkcl.so || cp ${kcl-lib}/lib/libkcl.so "$KCL_LIB_HOME/libkcl.so"
                [ "$(cat "$KCL_LIB_HOME/kcl.version" 2>/dev/null)" = "v${libVersion}-${goos}-${goarch system}" ] || printf "%s" "v${libVersion}-${goos}-${goarch system}" > "$KCL_LIB_HOME/kcl.version"
                export KCL_LIB_HOME
              '
            '';
          };
        in
        {
          inherit kcl kcl-lib kcl-language-server;
          default = kcl;
        }
      );
    };
}
