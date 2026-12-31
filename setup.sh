#!/bin/sh
# Builds OBS Fleet from this folder, installs it, and removes everything the build needed.
#   sh setup.sh          install or update
#   sh setup.sh --keep   the same, but keep the build files (faster next time)
#
# The build uses node_modules/, out/ and release/. They are deleted only after the
# new program has opened its window and shown its pages. If anything fails they stay, so a second try is quick. Node is used
# if you have it. If not, a temporary copy is downloaded into .setup/.
# Your instances, recordings and settings are kept elsewhere and are not touched.
set -eu

keep=
case ${1-} in
  '') ;;
  --keep) keep=1 ;;
  -h | --help) sed -n '2,/^set /{/^set /!s/^# \{0,1\}//p;}' "$0"; exit 0 ;;
  *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
esac

die() { printf '\nNot installed: %s\n' "$1" >&2; exit 1; }
step() { printf '\n== %s\n' "$1"; }

cd "$(dirname "$0")"
root=$(pwd -P)
[ -f electron.vite.config.ts ] || die "run this from the OBS Fleet source folder"
work=$root/.setup # everything this script downloads
version=$(sed -n 's/^  "version": "\(.*\)",$/\1/p' package.json)
if [ "$(uname -s)" = Darwin ]; then
  dir="$HOME/Applications/OBS Fleet.app"
  [ -w "/Applications/OBS Fleet.app" ] && dir="/Applications/OBS Fleet.app"
  run="$dir/Contents/MacOS/OBS Fleet"
else
  dir=$HOME/.local/lib/obs-fleet
  run=$dir/obs-multi-instance-client
fi
! pgrep -f "^$run" >/dev/null 2>&1 || die "OBS Fleet is open. Close it, then run this again"

# --- Node ---------------------------------------------------------------------------------
mkdir -p "$work"
export npm_config_cache="$work/npm" npm_config_update_notifier=false
if ! node -e 'const [a, b] = process.versions.node.split(".").map(Number); process.exit(a > 22 || (a === 22 && b >= 0) ? 0 : 1)' 2>/dev/null; then
  if [ ! -x "$work/node/bin/node" ]; then
    step "Downloading a temporary copy of Node"
    os=$(uname -s | tr '[:upper:]' '[:lower:]')
    case $(uname -m) in arm64 | aarch64) cpu=arm64 ;; *) cpu=x64 ;; esac
    from=https://nodejs.org/dist/latest-v24.x
    file=$(curl -fsSL "$from/SHASUMS256.txt" | grep -o "node-v[0-9.]*-$os-$cpu\.tar\.gz" | head -n 1)
    [ -n "$file" ] || die "Node could not be downloaded"
    rm -rf "$work/node.new"
    mkdir "$work/node.new"
    curl -fsSL "$from/$file" -o "$work/node.tar.gz" || die "Node could not be downloaded"
    tar -xzf "$work/node.tar.gz" -C "$work/node.new" --strip-components 1
    rm "$work/node.tar.gz"
    mv "$work/node.new" "$work/node"
  fi
  PATH=$work/node/bin:$PATH
fi

# --- Build and test -----------------------------------------------------------------------
export electron_config_cache="$work/electron" ELECTRON_BUILDER_CACHE="$work/electron-builder" CSC_IDENTITY_AUTO_DISCOVERY=false
step "Building and testing version $version"
npm ci --no-audit --no-fund --loglevel=error || die "the packages could not be installed"
npm test --silent || die "a test failed. An older version, if any, is unchanged"
npm run build --silent || die "the build failed"
rm -rf release
npx --no-install electron-builder --dir --publish never || die "the program could not be put together"
if [ "$(uname -s)" = Darwin ]; then
  built=$(echo release/mac*/"OBS Fleet.app")
  codesign --force --deep --sign - "$built" || die "the app could not be signed for this Mac"
  try="$built/Contents/MacOS/OBS Fleet"
else
  built=$(echo release/linux*unpacked)
  try=$built/obs-multi-instance-client
fi

step "Testing it (its window opens for a moment)"
if [ "$(uname -s)" = Linux ] && [ -z "${DISPLAY-}${WAYLAND_DISPLAY-}" ]; then
  echo "There is no screen here, so it was not started."
  [ -x "$try" ] || die "the program was not built"
else
  # The sandbox is off for this test only: a fresh copy cannot use it on every Linux (see below)
  OBSFLEET_SMOKE_TEST=1 "$try" --no-sandbox --user-data-dir="$work/profile" >"$work/test.log" 2>&1 ||
    { tail -n 20 "$work/test.log"; die "the new program does not work here. An older version, if any, is unchanged"; }
fi

# --- Install and clean up -----------------------------------------------------------------
step "Installing"
mkdir -p "$(dirname "$dir")"
rm -rf "$dir.new"
cp -R "$built" "$dir.new"
diff -r "$built" "$dir.new" >/dev/null || die "the copy is not complete. An older version, if any, is unchanged"
rm -rf "$dir"
mv "$dir.new" "$dir"
if [ "$(uname -s)" = Linux ]; then
  bin=$HOME/.local/bin
  share=${XDG_DATA_HOME:-$HOME/.local/share}
  mkdir -p "$bin" "$share/applications" "$share/icons/hicolor/512x512/apps"
  ln -sfn "$run" "$bin/obs-fleet"
  cp build/icon.png "$share/icons/hicolor/512x512/apps/obs-fleet.png"
  printf '%s\n' '[Desktop Entry]' 'Type=Application' 'Name=OBS Fleet' \
    'Comment=Run several OBS Studio instances at once' "Exec=\"$run\"" 'Icon=obs-fleet' 'Terminal=false' \
    'Categories=AudioVideo;' >"$share/applications/obs-fleet.desktop"
fi

if [ -n "$keep" ]; then
  step "Keeping the build files"
else
  step "Removing the build files and downloads"
  set -- "$work" node_modules out release
  size=$(du -shc "$@" 2>/dev/null | tail -n 1 | cut -f1)
  rm -rf "$@"
  echo "Freed $size"
fi
{ git rev-parse HEAD >.git/setup-installed; } 2>/dev/null || :

printf '\nOBS Fleet %s is installed. Open it from your applications.\n' "$version"
if [ "$(uname -s)" = Linux ] && ! unshare -Ur true 2>/dev/null; then
  printf 'This Linux needs one more step, once per version, or it will not open:\n  sudo chown root "%s" && sudo chmod 4755 "%s"\n' "$dir/chrome-sandbox" "$dir/chrome-sandbox"
fi
