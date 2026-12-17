#!/bin/sh
# Builds this tree's web app and puts it into the iPhone app (App/Generated/web, not committed).
set -e
cd "$(dirname "$0")/../../.."
./tg web --build
to=apps/phone-ios/App/Generated/web
rm -rf "$to"
mkdir -p "$to"
cp -R host/web/build/. "$to"
rm -f "$to/service-worker.js" "$to/_redirects"
