# idempiere-caddy.nix
# NixOS module for a Caddy reverse proxy in front of iDempiere
#
# The purpose of this module is to replace idempiere-nginx.nix: it does the
# same job - terminate TLS on 80/443 and proxy to Jetty on 127.0.0.1:8443 -
# with a smaller program.
#
# Workflow:
#   1. Prerequisites and service installed
#   2. Add to configuration.nix:
#      imports = [ ./idempiere-prerequisites.nix ./idempiere-service.nix ./idempiere-caddy.nix ];
#   3. Run: sudo nixos-rebuild switch
#
# Two things differ from the module it replaces, and both matter.
#
#   - Caddy does not compress a response unless it is asked to: `encode` is
#     not in its default handler chain. Without it the ZK theme is delivered
#     uncompressed - the stylesheet alone grows from 19 KB to 106 KB, and the
#     login page from 85 KB to 4.9 MB.
#
#   - Caddy has no equivalent of nginx's sub_filter, so the path-prefix
#     feature the nginx module carried is not here. It was unused - the
#     prefix is empty in every module - so nothing depends on its absence.
#
# The design note that records how this was measured:
# planning/caddy/reverse-proxy-migration.md

{ config, pkgs, lib, ... }:

let
  caddy = {
    # SSL certificate paths (self-signed, generated below if not exists)
    sslCertificate = "/etc/ssl/idempiere/idempiere.crt";
    sslCertificateKey = "/etc/ssl/idempiere/idempiere.key";
  };

  # iDempiere backend (Jetty)
  backend = {
    host = "127.0.0.1";
    port = 8443;
  };

in {
  #############################################################################
  # SSL Certificate Generation
  # Creates self-signed certificate if it doesn't exist
  # Note: caddy user must be able to read the key file
  #############################################################################
  system.activationScripts.caddySsl = ''
    SSL_DIR="/etc/ssl/idempiere"
    if [ ! -f "$SSL_DIR/idempiere.crt" ]; then
      mkdir -p "$SSL_DIR"
      ${pkgs.openssl}/bin/openssl req -x509 -nodes -days 3650 \
        -newkey rsa:2048 \
        -keyout "$SSL_DIR/idempiere.key" \
        -out "$SSL_DIR/idempiere.crt" \
        -subj "/CN=idempiere-container/O=iDempiere/C=US"
      chown caddy:caddy "$SSL_DIR/idempiere.key"
      chmod 600 "$SSL_DIR/idempiere.key"
      chmod 644 "$SSL_DIR/idempiere.crt"
      echo "Generated self-signed SSL certificate in $SSL_DIR"
    fi
  '';

  #############################################################################
  # Firewall - Caddy ports (Jetty only accessible on localhost)
  #############################################################################
  networking.firewall.allowedTCPPorts = [ 80 443 ];

  #############################################################################
  # Caddy reverse proxy
  #############################################################################
  services.caddy = {
    enable = true;
    package = pkgs.caddy;

    # The whole site is here. Caddy serves HTTPS on 443 and redirects HTTP
    # to it, so the redirect nginx spelled out is not needed.
    #
    # The admin API stays at Caddy's default - localhost only - because the
    # NixOS module reloads Caddy when this configuration changes, and the
    # reload goes through that API.
    #
    # The NixOS module formats the generated Caddyfile with `caddy fmt`, so
    # the indentation here does not have to be canonical.
    extraConfig = ''
      https://:443 {
        tls ${caddy.sslCertificate} ${caddy.sslCertificateKey}

        # Compress the response. This is not optional - Caddy does not
        # compress unless it is asked to.
        encode gzip zstd

        reverse_proxy https://${backend.host}:${toString backend.port} {
          transport http {
            # Jetty's certificate is self-signed and does not name the host
            tls_insecure_skip_verify
          }
          # Caddy passes the original Host header and appends to
          # X-Forwarded-For on its own. These are the ones it does not set.
          header_up Host {host}
          header_up X-Forwarded-Proto https
          header_up X-Real-IP {remote_host}
          # Jetty receives the request uncompressed, so Caddy is the one that
          # compresses it: one compression, and Caddy chooses the encoding.
          header_up Accept-Encoding ""
        }
      }
    '';
  };
}
