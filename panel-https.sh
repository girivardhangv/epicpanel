#!/usr/bin/env bash
# ============================================================================
# epicpanel-https — put the panel behind nginx + a free Let's Encrypt cert.
#
#   sudo epicpanel-https --domain panel.example.com
#   sudo epicpanel-https --domain panel.example.com --email ops@example.com
#
# What it does:
#   1. Writes an nginx vhost for the panel hostname, proxying to the API
#      (127.0.0.1:8080) with X-Forwarded-Proto / X-Forwarded-For / websockets.
#   2. Installs certbot + python3-certbot-nginx when missing.
#   3. Requests a certificate and configures the HTTP -> HTTPS redirect.
#   4. Records EPICPANEL_PUBLIC_URL / EPICPANEL_TRUSTED_PROXIES in api.env.
#
# Ports 80 and 443 must be reachable from the internet (ufw is handled by the
# installer; cloud security groups must be opened in the provider dashboard).
# Re-running is safe: certbot keeps a valid certificate until it is near expiry.
# ============================================================================
set -Eeuo pipefail

API_ENV="/etc/epicpanel/api.env"
NGINX_CONF="/etc/nginx/conf.d/epicpanel.conf"
UPSTREAM="127.0.0.1:8080"
DOMAIN="${PANEL_DOMAIN:-}"
EMAIL="${PANEL_HTTPS_EMAIL:-}"
REQUEST_CERT=1

log()  { printf '\033[1;34m[epicpanel-https]\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33m[epicpanel-https]\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[1;31m[epicpanel-https]\033[0m %s\n' "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: epicpanel-https --domain PANEL_HOSTNAME [--email ADDRESS]
                       [--port PORT] [--http-only]

  --domain      Panel hostname (must have an A/AAAA record for this server)
  --email       Let's Encrypt registration/expiry email (optional)
  --port        API port to proxy to (default: 8080)
  --http-only   Configure the nginx proxy only; do not request a certificate
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --domain)    DOMAIN="${2:?--domain needs a value}"; shift 2 ;;
    --email)     EMAIL="${2:?--email needs a value}"; shift 2 ;;
    --port)      UPSTREAM="127.0.0.1:${2:?--port needs a value}"; shift 2 ;;
    --http-only) REQUEST_CERT=0; shift ;;
    -h|--help)   usage; exit 0 ;;
    *)           usage >&2; exit 1 ;;
  esac
done

[ "$(id -u)" -eq 0 ] || die "run as root: sudo epicpanel-https --domain panel.example.com"

DOMAIN="$(printf '%s' "$DOMAIN" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')"
[ -n "$DOMAIN" ] || { usage >&2; exit 1; }
[[ "$DOMAIN" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]] || die "invalid hostname: $DOMAIN"
[[ "$DOMAIN" == *.* ]] || die "use a DNS hostname (e.g. panel.example.com), not a single label"
if [[ "$DOMAIN" =~ ^[0-9.]+$ ]]; then
  die "Let's Encrypt does not issue certificates for bare IP addresses — use a DNS hostname"
fi

command -v nginx >/dev/null 2>&1 || {
  log "Installing nginx…"
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -y >/dev/null
  apt-get install -y nginx >/dev/null
}

# --- nginx reverse proxy ----------------------------------------------------
log "Writing nginx vhost for $DOMAIN (proxy -> $UPSTREAM)…"
mkdir -p "$(dirname "$NGINX_CONF")"
cat >"$NGINX_CONF" <<EOF
# Managed by epicpanel-https — changes here are overwritten on the next run.
map \$http_upgrade \$epicpanel_connection_upgrade {
    default upgrade;
    ''      close;
}

server {
    listen 80;
    listen [::]:80;
    server_name $DOMAIN;

    client_max_body_size 1024m;

    location / {
        proxy_pass http://$UPSTREAM;
        proxy_http_version 1.1;
        proxy_set_header Host \$host;
        proxy_set_header X-Real-IP \$remote_addr;
        proxy_set_header X-Forwarded-For \$proxy_add_x_forwarded_for;
        proxy_set_header X-Forwarded-Proto \$scheme;
        proxy_set_header Upgrade \$http_upgrade;
        proxy_set_header Connection \$epicpanel_connection_upgrade;
        proxy_read_timeout 3600s;
        proxy_send_timeout 3600s;
        proxy_buffering off;
    }
}
EOF

if ! nginx -t; then
  rm -f "$NGINX_CONF"
  die "nginx rejected the generated vhost — removed it, panel left unchanged"
fi
systemctl enable nginx >/dev/null 2>&1 || true
systemctl reload nginx 2>/dev/null || systemctl restart nginx

# --- Let's Encrypt ----------------------------------------------------------
if [ "$REQUEST_CERT" = 1 ]; then
  if ! command -v certbot >/dev/null 2>&1; then
    log "Installing certbot…"
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -y >/dev/null
    apt-get install -y certbot python3-certbot-nginx >/dev/null
  fi

  CERTBOT_ARGS=(--nginx --reinstall -d "$DOMAIN" --non-interactive --agree-tos --redirect)
  if [ -n "$EMAIL" ]; then
    CERTBOT_ARGS+=(--email "$EMAIL")
  else
    CERTBOT_ARGS+=(--register-unsafely-without-email)
  fi

  log "Requesting a Let's Encrypt certificate for $DOMAIN…"
  if ! certbot "${CERTBOT_ARGS[@]}"; then
    warn "Certificate request failed — the panel is still served over HTTP at http://$DOMAIN"
    warn "Check that $DOMAIN points at this server and that ports 80/443 are open (ufw + cloud security group), then re-run:"
    warn "  sudo epicpanel-https --domain $DOMAIN"
    exit 1
  fi
fi

# --- Panel environment ------------------------------------------------------
set_env() {
  local key="$1" value="$2"
  touch "$API_ENV"
  chmod 600 "$API_ENV" 2>/dev/null || true
  if grep -q "^${key}=" "$API_ENV"; then
    sed -i "s|^${key}=.*|${key}=${value}|" "$API_ENV"
  else
    printf '%s=%s\n' "$key" "$value" >>"$API_ENV"
  fi
}

if [ "$REQUEST_CERT" = 1 ]; then
  set_env EPICPANEL_PUBLIC_URL "https://$DOMAIN"
else
  set_env EPICPANEL_PUBLIC_URL "http://$DOMAIN"
fi
set_env EPICPANEL_TRUSTED_PROXIES "127.0.0.1/32"

if [ "$REQUEST_CERT" = 1 ]; then
  log "Panel is live at https://$DOMAIN (HTTP redirects to HTTPS)."
else
  log "Panel is live at http://$DOMAIN (HTTP only)."
fi
log "The API keeps running unchanged; new env values apply to the next restart/CLI run."
