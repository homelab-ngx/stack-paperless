{ config, lib, pkgs, ... }:

# Paperless-ngx from nixpkgs' module, with PostgreSQL 17, Redis, Apache Tika
# and Gotenberg.
#
# State layout:
#   /pool/paperless/media     original documents, archive PDFs, thumbnails (MEDIA_DIR)
#   /pool/paperless/consume   scan drop folder (CONSUME_DIR, optional host bind)
#   /var/lib/paperless        secret key, classification model, search index
#   /var/backup/postgresql    PostgreSQL dump for backups

let
  port = 28981;
  dataDir = "/var/lib/paperless";
  mediaDir = "/pool/paperless/media";
  consumeDir = "/pool/paperless/consume";
  envFile = "/run/paperless-homelab/env";
  manage = "${config.services.paperless.manage}/bin/paperless-manage";

  # Writes /run/paperless-homelab/env from /run/secrets before Paperless units
  # start. Format stays compatible with both systemd EnvironmentFile and bash
  # source (used by paperless-manage).
  writeRuntimeEnv = pkgs.writeShellScript "paperless-homelab-config" ''
    set -eu
    umask 077
    value() { if [ -s "/run/secrets/$1" ]; then cat "/run/secrets/$1"; fi; }

    domain=$(value HOMELAB_DOMAIN)
    gateway=$(value HOMELAB_GATEWAY)
    hostname=$(cat /etc/hostname 2>/dev/null || echo paperless)

    install -d -m 0750 -o root -g paperless /run/paperless-homelab
    tmp=${envFile}.tmp
    : > "$tmp"

    hosts="localhost,paperless"
    if [ -n "$hostname" ] && [ "$hostname" != "paperless" ]; then
      hosts="$hosts,$hostname"
    fi
    if [ -n "$gateway" ]; then
      stack_ip="''${gateway%.*}.2"
      hosts="$hosts,$stack_ip"
      printf 'PAPERLESS_TRUSTED_PROXIES=%s\n' "$gateway" >> "$tmp"
    else
      printf 'PAPERLESS_TRUSTED_PROXIES=10.99.0.0/16\n' >> "$tmp"
    fi
    if [ -n "$domain" ]; then
      printf 'PAPERLESS_URL=https://paperless.%s\n' "$domain" >> "$tmp"
      hosts="paperless.$domain,$hosts"
    fi
    printf 'PAPERLESS_ALLOWED_HOSTS=%s\n' "$hosts" >> "$tmp"

    # Sign-in through an OIDC provider when all three variables are set.
    issuer=$(value OIDC_ISSUER_URL)
    client=$(value OIDC_CLIENT_ID)
    if [ -n "$issuer" ] && [ -n "$client" ] && [ -s /run/secrets/OIDC_CLIENT_SECRET ]; then
      issuer="''${issuer%/}"
      secret=$(cat /run/secrets/OIDC_CLIENT_SECRET)
      # Escape single quotes as \u0027 so single-quoted JSON parses identically
      # under systemd EnvironmentFile= and bash source.
      providers=$(${pkgs.jq}/bin/jq -cn \
        --arg issuer "$issuer" \
        --arg client "$client" \
        --arg secret "$secret" \
        '{
          openid_connect: {
            SCOPE: ["openid", "profile", "email"],
            APPS: [{
              provider_id: "sso",
              name: "OIDC",
              client_id: $client,
              secret: $secret,
              settings: {
                server_url: $issuer,
                fetch_userinfo: true
              }
            }]
          }
        }' | ${pkgs.gnused}/bin/sed "s/'/\\\\u0027/g")
      printf 'PAPERLESS_APPS=allauth.socialaccount.providers.openid_connect\n' >> "$tmp"
      printf 'PAPERLESS_SOCIAL_AUTO_SIGNUP=true\n' >> "$tmp"
      printf "PAPERLESS_SOCIALACCOUNT_PROVIDERS='%s'\n" "$providers" >> "$tmp"
    fi

    chown root:paperless "$tmp"
    chmod 0640 "$tmp"
    mv "$tmp" ${envFile}
  '';

  # Creates the initial admin account on first boot if no superuser exists yet.
  # When ADMIN_PASSWORD is unset, writes the generated password to
  # /var/lib/paperless/first-admin-password (root-only).
  initSuperuser = pkgs.writeShellScript "paperless-homelab-init" ''
    set -eu
    umask 077

    count=$(${pkgs.util-linux}/bin/runuser -u postgres -- \
      ${config.services.postgresql.package}/bin/psql -tAc \
      "SELECT COUNT(*) FROM auth_user WHERE is_superuser = true" paperless)
    if [ "''${count:-0}" -gt 0 ]; then
      exit 0
    fi

    if [ -s /run/secrets/ADMIN_PASSWORD ]; then
      PAPERLESS_ADMIN_PASSWORD=$(cat /run/secrets/ADMIN_PASSWORD) \
        ${manage} manage_superuser
    else
      password=$(${pkgs.openssl}/bin/openssl rand -base64 18 | tr -d '\n')
      PAPERLESS_ADMIN_PASSWORD="$password" ${manage} manage_superuser
      printf '%s\n' "$password" > ${dataDir}/first-admin-password.tmp
      chown root:root ${dataDir}/first-admin-password.tmp
      chmod 0600 ${dataDir}/first-admin-password.tmp
      mv ${dataDir}/first-admin-password.tmp ${dataDir}/first-admin-password
    fi
  '';
in
{
  services.paperless = {
    enable = true;
    address = "0.0.0.0";
    inherit port dataDir mediaDir;
    consumptionDir = consumeDir;
    database.createLocally = true;
    configureTika = true;
    environmentFile = envFile;
    settings = {
      PAPERLESS_PROXY_SSL_HEADER = [ "HTTP_X_FORWARDED_PROTO" "https" ];
      PAPERLESS_ENABLE_UPDATE_CHECK = false;
    };
  };

  # nixpkgs' paperless module omits isSystemUser, relying on its static uid;
  # setting it here keeps the NixOS user assertion green when the host module
  # assigns a stack uid above 1000.
  users.users.paperless.isSystemUser = true;

  # Paperless-ngx 3.5.x uses gotenberg-client 1.2 against Gotenberg 8's API;
  # nixpkgs' gotenberg moved to v9, which removed /forms/pdfengines/merge and
  # renamed the pdfa field. Pin Gotenberg 8 until Paperless-ngx supports v9.
  services.gotenberg.package = pkgs.callPackage ./gotenberg.nix { };

  # Pinned: a new major version needs a dump and restore.
  services.postgresql.package = pkgs.postgresql_17;

  # A dump next to the database: it restores where a copy of a running
  # Postgres data directory may not. The manifest names the dump unit as the
  # backup's prepare step, so a backup run takes a fresh dump first.
  services.postgresqlBackup = {
    enable = true;
    databases = [ "paperless" ];
    location = "/var/backup/postgresql";
    compression = "zstd";
    startAt = "*-*-* 02:30:00";
  };

  # Runs before every Paperless unit start (no RemainAfterExit) so setting OIDC
  # variables and restarting paperless-web.service applies them without a stack
  # restart.
  systemd.services.paperless-homelab-config = {
    description = "Write Paperless-ngx runtime environment from homelab secrets";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = writeRuntimeEnv;
    };
  };

  systemd.services.paperless-homelab-init = {
    description = "Create initial Paperless-ngx superuser on first boot";
    wantedBy = [ "multi-user.target" ];
    after = [
      "paperless-homelab-config.service"
      "paperless-scheduler.service"
      "postgresql.target"
      "redis-paperless.service"
    ];
    requires = [
      "paperless-homelab-config.service"
      "paperless-scheduler.service"
      "postgresql.target"
    ];
    before = [ "paperless-web.service" ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = initSuperuser;
    };
  };

  systemd.services.paperless-secret-key = {
    after = [ "paperless-homelab-config.service" ];
    requires = [ "paperless-homelab-config.service" ];
  };

  systemd.services.paperless-scheduler = {
    after = [ "paperless-homelab-config.service" ];
    requires = [ "paperless-homelab-config.service" ];
  };

  systemd.services.paperless-task-queue = {
    after = [
      "paperless-homelab-config.service"
      "redis-paperless.service"
      "tika.service"
      "gotenberg.service"
    ];
    requires = [ "paperless-homelab-config.service" ];
    wants = [
      "redis-paperless.service"
      "tika.service"
      "gotenberg.service"
    ];
  };

  systemd.services.paperless-consumer = {
    after = [
      "paperless-homelab-config.service"
      "redis-paperless.service"
    ];
    requires = [ "paperless-homelab-config.service" ];
    wants = [ "redis-paperless.service" ];
  };

  systemd.services.paperless-web = {
    after = [
      "paperless-homelab-config.service"
      "paperless-homelab-init.service"
      "redis-paperless.service"
    ];
    requires = [ "paperless-homelab-config.service" ];
    wants = [
      "paperless-homelab-init.service"
      "redis-paperless.service"
    ];
  };

  environment.systemPackages = [ pkgs.zstd ];
}
