{ config, lib, pkgs, ... }:

let
  settings = config.services.hanix.hanixapp.postgresql;
  roleNames = map (role: role.name) settings.roles;
  databaseNames = map (database: database.name) settings.databases;
  hostRules = lib.concatMapStringsSep "\n" (client: "host all all ${client} scram-sha-256") settings.allowedClients;
  roleSetup = lib.concatMapStringsSep "\n" (role: ''
    password="$(${pkgs.coreutils}/bin/cat ${lib.escapeShellArg role.passwordFile})"
    if [ "''${#password}" -ne 64 ] || ! [[ "$password" =~ ^[a-f0-9]{64}$ ]]; then
      echo "invalid PostgreSQL role secret for ${role.name}" >&2
      exit 1
    fi
    {
      printf '%s\n' "SET log_min_error_statement TO 'panic';"
      printf '%s\n' "\\set role_password $password"
      printf '%s\n' "SELECT 'CREATE ROLE ${role.name} LOGIN' WHERE NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = '${role.name}')"
      printf '%s\n' '\gexec'
      printf '%s\n' "ALTER ROLE ${role.name} PASSWORD :'role_password';"
    } | ${settings.package}/bin/psql --no-psqlrc --set=ON_ERROR_STOP=1 --dbname=postgres
  '') settings.roles;
  databaseSetup = lib.concatMapStringsSep "\n" (database: ''
    ${settings.package}/bin/psql --no-psqlrc --set=ON_ERROR_STOP=1 --dbname=postgres <<'SQL'
    SELECT 'CREATE DATABASE ${database.name} OWNER ${database.owner}'
    WHERE NOT EXISTS (SELECT 1 FROM pg_database WHERE datname = '${database.name}')
    \gexec
    ALTER DATABASE ${database.name} OWNER TO ${database.owner};
    SQL
  '') settings.databases;
in {
  options.services.hanix.hanixapp.postgresql = {
    package = lib.mkOption {
      type = lib.types.package;
      default = null;
    };
    dataPath = lib.mkOption {
      type = lib.types.str;
      default = "/srv/hanix/apps/postgresql";
    };
    allowedClients = lib.mkOption {
      type = lib.types.listOf (lib.types.strMatching "[0-9A-Fa-f:.]+/[0-9]{1,3}");
      default = [ ];
      description = "Private CIDR addresses allowed to connect to PostgreSQL.";
    };
    listenAddresses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "127.0.0.1" ];
    };
    interface = lib.mkOption {
      type = lib.types.str;
      default = "eth0";
    };
    roles = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption {
            type = lib.types.strMatching "[a-z][a-z0-9_]*";
          };
          passwordFile = lib.mkOption {
            type = lib.types.str;
          };
        };
      });
      default = [ ];
      description = "Least-privilege database roles and runtime SOPS password paths.";
    };
    databases = lib.mkOption {
      type = lib.types.listOf (lib.types.submodule {
        options = {
          name = lib.mkOption { type = lib.types.strMatching "[a-z][a-z0-9_]*"; };
          owner = lib.mkOption { type = lib.types.strMatching "[a-z][a-z0-9_]*"; };
        };
      });
      default = [ ];
      description = "Databases created idempotently and owned by their named application roles.";
    };
  };

  config = lib.mkIf settings.enabled {
    assertions = [
      {
        assertion = settings.package != null;
        message = "enabled HaNix PostgreSQL app requires its pinned package";
      }
      {
        assertion = builtins.elem settings.dataPath settings.storage;
        message = "PostgreSQL data requires its declared fleet storage path";
      }
      {
        assertion = builtins.elem "127.0.0.1" settings.listenAddresses;
        message = "PostgreSQL must retain its local administrative socket endpoint";
      }
      {
        assertion = builtins.length roleNames == builtins.length (lib.unique roleNames);
        message = "PostgreSQL role names must be unique";
      }
      {
        assertion = builtins.length databaseNames == builtins.length (lib.unique databaseNames);
        message = "PostgreSQL database names must be unique";
      }
      {
        assertion = builtins.all (database: builtins.elem database.owner roleNames) settings.databases;
        message = "each PostgreSQL database owner must be a configured application role";
      }
      {
        assertion = !(builtins.elem "postgres" roleNames);
        message = "the built-in PostgreSQL superuser cannot be configured as an app role";
      }
      {
        assertion = lib.all (address: address != "0.0.0.0" && address != "::") settings.listenAddresses;
        message = "PostgreSQL must not listen on wildcard addresses";
      }
      {
        assertion = lib.all (address: builtins.elem address [ "127.0.0.1" "::1" ] || settings.allowedClients != [ ]) settings.listenAddresses;
        message = "private PostgreSQL listeners require explicit client CIDRs";
      }
    ];

    services.postgresql = {
      enable = true;
      package = settings.package;
      dataDir = "${settings.dataPath}/data";
      initdbArgs = [ "--allow-group-access" ];
      ensureDatabases = roleNames;
      ensureUsers = map (role: {
        name = role.name;
        ensureDBOwnership = true;
      }) settings.roles;
      settings = {
        listen_addresses = lib.mkForce (lib.concatStringsSep "," settings.listenAddresses);
        port = 5432;
        password_encryption = "scram-sha-256";
        fsync = true;
        synchronous_commit = "on";
        shared_buffers = "256MB";
        work_mem = "4MB";
        max_connections = 80;
      };
      authentication = lib.mkForce ''
        local all postgres peer
        local all all peer
        host all all 127.0.0.1/32 scram-sha-256
        ${hostRules}
      '';
    };

    systemd.services.postgresql = {
      wantedBy = lib.mkForce [ ];
      postStart = lib.mkAfter (roleSetup + "\n" + databaseSetup);
      restartIfChanged = false;
      serviceConfig.TimeoutStartSec = 900;
      serviceConfig.TimeoutStopSec = 900;
    };
    systemd.targets.postgresql.wantedBy = lib.mkForce [ ];
    networking.firewall.interfaces.${settings.interface}.allowedTCPPorts = [ 5432 ];
  };
}
