#!/usr/bin/env bash
set -e  # Exit immediately if any command fails

SOURCE_DIR="$HOME/financeTracker/dist"
DEST_DIR="/usr/share/nginx/fin-genius"

echo "Starting deployment..."

# 1. Ensure destination folder exists
sudo mkdir -p "$DEST_DIR"

# 2. Clear old build files (prevents stale JS/CSS chunks from piling up)
sudo rm -rf "${DEST_DIR:?}"/*

# 3. Copy new build files into the Nginx folder
sudo cp -rf "$SOURCE_DIR"/* "$DEST_DIR"/

# 4. Set ownership so Nginx can read the files cleanly
sudo chown -R nginx:nginx "$DEST_DIR"

# 5. Reload Nginx to serve the updated files
sudo systemctl reload nginx

echo "Deployment complete!"
