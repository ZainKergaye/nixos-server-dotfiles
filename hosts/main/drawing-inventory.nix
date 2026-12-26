{ config, ... }:

let
  hostname = "drawings.kergaye.com";
  tokenService = "drawing-inventory-acme-token";
  cloudflareCredentials = config.sops.secrets.cloudflare-ddns-token.path;
in
{
  networking.firewall.interfaces.${config.router.WANif}.allowedTCPPorts = [ 3002 ];

  services.cloudflare-ddns.ip4Domains = config.services.cloudflare-ddns.domains ++ [ hostname ];

  # The DDNS credential is a dotenv file. Lego expects a token file.
  systemd.services.${tokenService} = {
    after = [ "sops-install-secrets.service" ];
    serviceConfig = {
      Type = "oneshot";
      RemainAfterExit = true;
      EnvironmentFile = cloudflareCredentials;
      RuntimeDirectory = tokenService;
      RuntimeDirectoryMode = "0700";
      UMask = "0077";
    };
    script = ''
      token="''${CLOUDFLARE_API_TOKEN:-''${CF_API_TOKEN:-}}"
      test -n "$token"
      printf '%s\n' "$token" > "$RUNTIME_DIRECTORY/token"
    '';
  };

  sops.secrets.cloudflare-ddns-token.restartUnits = [ "${tokenService}.service" ];
  systemd.services."acme-order-renew-${hostname}" = {
    requires = [ "${tokenService}.service" ];
    after = [ "${tokenService}.service" ];
  };

  security.acme.acceptTerms = true;
  security.acme.certs.${hostname} = {
    dnsProvider = "cloudflare";
    credentialFiles.CF_DNS_API_TOKEN_FILE = "/run/${tokenService}/token";
  };

  services.caddy = {
    globalConfig = "auto_https disable_redirects";
    virtualHosts."https://${hostname}:3002" = {
      listenAddresses = [ "0.0.0.0" ];
      useACMEHost = hostname;
      extraConfig = ''
        reverse_proxy http://10.10.10.14:3002
      '';
    };
  };
}
