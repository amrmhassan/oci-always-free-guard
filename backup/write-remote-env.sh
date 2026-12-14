#!/usr/bin/env bash
# Write /etc/pg-backup/remote.env from stdin without echoing secrets.
# Usage (on the VM): sudo ./write-remote-env.sh   then paste three lines:
#   endpoint URL, access key id, secret access key
set -euo pipefail
umask 077
read -r endpoint
read -r key_id
read -rs secret
[[ $endpoint == https://* && -n $key_id && -n $secret ]] || { echo "missing value, nothing saved" >&2; exit 1; }
mkdir -p /etc/pg-backup
tmp=$(mktemp /etc/pg-backup/.remote.env.XXXXXX)
cat > "$tmp" <<EOT
RCLONE_CONFIG_R2_TYPE=s3
RCLONE_CONFIG_R2_PROVIDER=Cloudflare
RCLONE_CONFIG_R2_ENDPOINT=$endpoint
RCLONE_CONFIG_R2_ACCESS_KEY_ID=$key_id
RCLONE_CONFIG_R2_SECRET_ACCESS_KEY=$secret
RCLONE_CONFIG_R2_NO_CHECK_BUCKET=true
EOT
chmod 600 "$tmp"
mv "$tmp" /etc/pg-backup/remote.env
echo "saved: $(wc -l < /etc/pg-backup/remote.env) lines"
