#!/usr/bin/env bash
# gen-homepage-icons.sh — Download icons referenced in services.yaml and
# generate the homepage-icons ConfigMap.
#
# Why local icons: homepage resolves `mdi-*` icon names by fetching SVG masks
# from cdn.jsdelivr.net IN THE BROWSER — icons vanish for any client without
# internet access to the CDN. Referencing `icon: /icons/<name>.svg` instead
# serves the file from /app/public/icons (mounted from this ConfigMap), which
# renders deterministically and works offline.
set -Eeuo pipefail
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/lib.sh"

SERVICES="$REPO_DIR/helm/homepage/config/services.yaml"
ICON_DIR="$REPO_DIR/helm/homepage/icons"
OUT="$MANIFEST_DIR/homepage/homepage-icons-configmap.yaml"
MDI_VERSION="7.4.47"   # pinned @mdi/svg npm package version
ICON_FILL="#e4e4e7"    # light gray fill — icons render via <img> (no theme color)

mkdir -p "$ICON_DIR"

# Collect icon names referenced as /icons/<name>.svg in services.yaml
mapfile -t ICONS < <(grep -oE '/icons/[A-Za-z0-9_-]+\.svg' "$SERVICES" \
  | sed 's|/icons/||; s|\.svg$||' | sort -u)

if [[ ${#ICONS[@]} -eq 0 ]]; then
  warn "No /icons/ references in services.yaml — nothing to download"
fi

for name in "${ICONS[@]}"; do
  dest="$ICON_DIR/$name.svg"
  if [[ -f "$dest" ]]; then
    continue
  fi
  info "Downloading mdi icon: $name"
  url="https://cdn.jsdelivr.net/npm/@mdi/svg@$MDI_VERSION/svg/$name.svg"
  tmp="$(mktemp)"
  if curl -fsSL -m 30 "$url" -o "$tmp" && grep -q '<svg' "$tmp"; then
    # Bake in a visible fill — the SVG renders via <img>, so it inherits no color
    sed -i "s|<path |<path fill=\"$ICON_FILL\" |g" "$tmp"
    mv "$tmp" "$dest"
    ok "  $name.svg"
  else
    rm -f "$tmp"
    fail "  $name — not found in @mdi/svg@$MDI_VERSION (check the icon name in services.yaml)"
  fi
done

# Warn about CDN-dependent prefixed icons (browser must reach jsdelivr)
if grep -qE 'icon: (mdi|si)-' "$SERVICES"; then
  warn "services.yaml still has mdi-/si- prefixed icons — those fetch from a CDN in the browser."
  warn "For local/offline icons use: icon: /icons/<name>.svg (then re-run this script)"
fi

kubectl create configmap homepage-icons -n glasswing \
  --from-file="$ICON_DIR/" \
  --dry-run=client -o yaml > "$OUT"
ok "Icons ConfigMap written: $OUT (${#ICONS[@]} icons)"
echo "  Commit + push to sync via Flux."