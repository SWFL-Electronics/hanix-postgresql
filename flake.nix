{
  description = "PostgreSQL as a scheduler-managed HaNix application";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-24.11";

  outputs = { self, nixpkgs, ... }:
    let
      system = "x86_64-linux";
      pkgs = import nixpkgs { inherit system; };
      package = pkgs.postgresql_17;
      storagePath = "/srv/hanix/apps/postgresql";
      testSystem = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          ({ lib, ... }: {
            options.services.hanix.hanixapp.postgresql = {
              enabled = lib.mkOption { type = lib.types.bool; default = false; };
              storage = lib.mkOption { type = lib.types.listOf lib.types.str; default = [ storagePath ]; };
            };
            config = {
              system.stateVersion = "24.11";
              services.hanix.hanixapp.postgresql = {
                enabled = true;
                package = package;
                allowedClients = [ "192.0.2.10/32" ];
                listenAddresses = [ "127.0.0.1" "192.0.2.20" ];
                roles = [ { name = "acceptance"; passwordFile = "/run/secrets/acceptance"; } ];
                databases = [ { name = "acceptance"; owner = "acceptance"; } ];
              };
            };
          })
          self.nixosModules.default
        ];
      };
    in {
      packages.${system}.default = package;
      nixosModules.default = ./module.nix;
      hanixApps.postgresql = {
        schemaVersion = 1;
        appId = "hanix.postgresql";
        instanceId = "postgresql";
        version = "${package.version}-hanix-2";
        systems = [ system ];
        capabilities = { storage = true; sso = false; web = false; vip = false; };
        module = self.nixosModules.default;
        inherit package;
        units = [ "postgresql.service" ];
        mainUnit = "postgresql.service";
        port = 5432;
        readiness = "tcp";
        readinessPath = "/";
        startupTimeout = 900;
        shutdownTimeout = 900;
        resources = { cpuShares = 200; memoryBytes = 1073741824; diskBytes = 8589934592; };
        dependencies = [ ];
        storage = [ storagePath ];
      };
      checks.${system}.application = pkgs.runCommand "hanix-postgresql-application" { } ''
        test -x ${package}/bin/postgres
        test -x ${package}/bin/pg_dump
        test '${package.version}' = 17.5
        test '${toString testSystem.config.services.postgresql.enable}' = 1
        test '${toString (builtins.elem "--allow-group-access" testSystem.config.services.postgresql.initdbArgs)}' = 1
        test '${toString testSystem.config.systemd.services.postgresql.serviceConfig.TimeoutStartSec}' = 900
        test '${toString testSystem.config.systemd.services.postgresql.serviceConfig.TimeoutStopSec}' = 900
        test '${toString (builtins.length testSystem.config.systemd.services.postgresql.wantedBy)}' = 0
        test '${toString (builtins.length testSystem.config.systemd.targets.postgresql.wantedBy)}' = 0
        test '${toString (nixpkgs.lib.strings.hasInfix "CREATE ROLE acceptance LOGIN" testSystem.config.systemd.services.postgresql.postStart)}' = 1
        test '${toString (nixpkgs.lib.strings.hasInfix "CREATE DATABASE acceptance OWNER acceptance" testSystem.config.systemd.services.postgresql.postStart)}' = 1
        test '${toString (nixpkgs.lib.strings.hasInfix "SET log_min_error_statement TO 'panic'" testSystem.config.systemd.services.postgresql.postStart)}' = 1
        test '${toString (nixpkgs.lib.strings.hasInfix "X-RestartIfChanged=false" testSystem.config.systemd.units."postgresql.service".text)}' = 1
        test '${testSystem.config.services.postgresql.dataDir}' = '${storagePath}/data'
        test '${toString (builtins.elem 5432 testSystem.config.networking.firewall.interfaces.eth0.allowedTCPPorts)}' = 1
        touch $out
      '';
    };
}
