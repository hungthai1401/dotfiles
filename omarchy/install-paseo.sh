#!/usr/bin/env bash
# Install or update the Paseo desktop app from GitHub releases.
#
# Usage: install-paseo.sh [tag]      e.g. install-paseo.sh v0.16.2-2
#   no tag -> latest release of $PASEO_REPO
#
# The release AppImage is extracted instead of run, so the app no longer runs
# from a FUSE mount under /tmp, and its built-in updater (which points at
# upstream getpaseo/paseo) stays off. Layout under $PASEO_APP_DIR
# (default ~/Applications/Paseo):
#   <version>/   one extracted build per release
#   current  ->  <version>, the build the launcher runs
# Builds no process runs from are deleted, as is the old single-file
# ~/Applications/Paseo.AppImage. To go back, run the script with an older tag.
#
# Quitting the app leaves its daemon running, and the next launch reuses that
# daemon even from another build (fork builds all report the same daemon
# version). So the script stops a daemon that runs from any other build; the
# next app launch starts it from this one. Stopping the daemon ends running
# agents. Quit the app before running this.
#
# Chromium flags for the launcher come from $PASEO_FLAGS_FILE
# (default ~/.config/paseo-flags.conf), one per line, like chromium-flags.conf.
# The file is created with --ozone-platform=x11 when missing: IBus (Vikey) only
# reaches Electron through XWayland on Hyprland. Rerun the script after editing it.
set -euo pipefail

REPO="${PASEO_REPO:-hungthai1401/app}"
APP_DIR="${PASEO_APP_DIR:-$HOME/Applications/Paseo}"
LEGACY_APPIMAGE="$HOME/Applications/Paseo.AppImage"
FLAGS_FILE="${PASEO_FLAGS_FILE:-$HOME/.config/paseo-flags.conf}"
DESKTOP_FILE="$HOME/.local/share/applications/paseo.desktop"

for cmd in curl jq sha256sum; do
  command -v "$cmd" >/dev/null || { echo "missing dependency: $cmd" >&2; exit 1; }
done

case "$(uname -m)" in
  x86_64) arch=x86_64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac

# One line per process running a Paseo build: pid, executable, command line.
# Matches extracted builds, AppImage mounts and the AppImage runtime itself.
paseo_procs() {
  local p exe
  for p in /proc/[0-9]*; do
    exe=$(readlink "$p/exe" 2>/dev/null) || continue
    [[ $exe == */Paseo.bin || $exe == "$LEGACY_APPIMAGE"* ]] || continue
    printf '%s\t%s\t%s\n' "${p#/proc/}" "$exe" "$(tr '\0' ' ' <"$p/cmdline" 2>/dev/null)"
  done
}

# PIDs of processes whose executable lives under the given path prefix.
procs_under() {
  local procs
  procs=$(paseo_procs)
  awk -F'\t' -v d="$1" 'index($2, d) == 1 { print $1 }' <<<"$procs"
}

# Only the desktop UI starts a Chromium zygote; the daemon runs Electron as Node.
# Reads the full list first: grep -q closing the pipe early trips pipefail.
ui_running() {
  local procs
  procs=$(paseo_procs)
  grep -q -- '--type=zygote' <<<"$procs"
}

if [[ -n ${1:-} ]]; then
  api="https://api.github.com/repos/$REPO/releases/tags/$1"
else
  api="https://api.github.com/repos/$REPO/releases/latest"
fi

curl_args=(-fsSL -H 'Accept: application/vnd.github+json')
[[ -n ${GITHUB_TOKEN:-} ]] && curl_args+=(-H "Authorization: Bearer $GITHUB_TOKEN")
release=$(curl "${curl_args[@]}" "$api")

tag=$(jq -r '.tag_name' <<<"$release")
version=${tag#v}
asset="Paseo-$version-$arch.AppImage"
url=$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$release")
digest=$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .digest // empty' <<<"$release")
sha=${digest#sha256:}
[[ -n $url ]] || { echo "release $tag has no asset $asset" >&2; exit 1; }

mkdir -p "$APP_DIR"
APP_DIR=$(realpath "$APP_DIR")
dest="$APP_DIR/$version"

# The AppImage digest is kept beside the build so a re-published tag is noticed.
if [[ -x $dest/AppRun && ( -z $sha || $(cat "$dest/.appimage-sha256" 2>/dev/null) == "$sha" ) ]]; then
  echo "Paseo $version is already installed at $dest"
else
  if [[ -n $(procs_under "$dest/") ]]; then
    echo "Paseo is running from $dest; quit it and rerun this script" >&2
    exit 1
  fi
  echo "downloading $asset ($tag)"
  staging=$(mktemp -d "$APP_DIR/.staging.XXXXXX")
  trap 'rm -rf "$staging"' EXIT
  curl -fL --progress-bar -o "$staging/Paseo.AppImage" "$url"
  if [[ -n $sha ]]; then
    echo "$sha  $staging/Paseo.AppImage" | sha256sum -c --quiet - \
      || { echo "sha256 mismatch for $asset" >&2; exit 1; }
  else
    echo "warning: release has no digest, skipping sha256 check" >&2
  fi
  chmod 755 "$staging/Paseo.AppImage"
  echo "extracting to $dest"
  (cd "$staging" && ./Paseo.AppImage --appimage-extract >/dev/null)
  if [[ -n $sha ]]; then echo "$sha" >"$staging/squashfs-root/.appimage-sha256"; fi
  rm -rf "$dest"
  mv "$staging/squashfs-root" "$dest"
  rm -rf "$staging"
  trap - EXIT
fi
ln -sfn "$version" "$APP_DIR/current"

if [[ ! -f $FLAGS_FILE ]]; then
  mkdir -p "$(dirname "$FLAGS_FILE")"
  cat >"$FLAGS_FILE" <<'EOF'
# Chromium flags for the Paseo desktop launcher, one per line.
# Applied by ~/Projects/paseo-app/install-paseo.sh; rerun it after editing.
# IBus (Vikey) cannot reach Wayland-native Electron on Hyprland, so run Paseo
# under XWayland to type Vietnamese.
--ozone-platform=x11
EOF
  echo "created $FLAGS_FILE"
fi
flags=$(sed -e 's/#.*//' "$FLAGS_FILE" | xargs)

mkdir -p "$(dirname "$DESKTOP_FILE")"
cat >"$DESKTOP_FILE" <<EOF
[Desktop Entry]
Name=Paseo
Comment=Paseo desktop app (Electron wrapper)
Exec=$APP_DIR/current/AppRun ${flags:+$flags }--class=Paseo %U
Terminal=false
Type=Application
Icon=Paseo
StartupWMClass=Paseo
MimeType=x-scheme-handler/paseo;
Categories=Development;
X-AppImage-Version=$version
EOF
if command -v update-desktop-database >/dev/null; then
  update-desktop-database "$(dirname "$DESKTOP_FILE")" || true
fi

echo "Paseo $version installed: $dest"
echo "launcher flags: ${flags:-none}"

# A daemon from another build keeps running after the app quits; stop it with
# the CLI of its own build so the next launch starts this one.
stopped=
supervisor=$(paseo_procs | awk -F'\t' '$3 ~ /^Paseo Supervisor/ && !n++ { print $1 }')
if [[ -n $supervisor ]]; then
  build=$(dirname "$(readlink "/proc/$supervisor/exe")")
  if [[ $build != "$dest" ]]; then
    if ui_running; then
      echo "the Paseo daemon runs from another build ($build); quit Paseo and rerun this script" >&2
      exit 1
    fi
    echo "stopping the Paseo daemon running from $build"
    "$build/resources/bin/paseo" daemon stop
    stopped=1
  fi
elif ui_running && [[ -z $(procs_under "$dest/") ]]; then
  echo "Paseo is running another build; restart it to use $version"
fi

# Processes from the stopped build (terminal worker, AppImage runtime) exit
# shortly after the daemon; give them a few seconds before cleaning up.
if [[ -n $stopped ]]; then
  for _ in {1..10}; do
    [[ -z $(paseo_procs | awk -F'\t' -v d="$dest/" 'index($2, d) != 1') ]] && break
    sleep 1
  done
fi

for dir in "$APP_DIR"/*/; do
  dir=${dir%/}
  [[ -L $dir || $dir == "$dest" || ! -e $dir/AppRun ]] && continue
  pids=$(procs_under "$dir/" | xargs)
  if [[ -n $pids ]]; then
    echo "kept $dir: still used by pid $pids"
  else
    rm -rf "$dir"
    echo "removed $dir"
  fi
done

if [[ -e $LEGACY_APPIMAGE ]]; then
  pids=$(paseo_procs | awk -F'\t' -v f="$LEGACY_APPIMAGE" 'index($2, f) == 1 || $2 ~ /^\/tmp\/\.mount_Paseo/ { print $1 }' | xargs)
  if [[ -n $pids ]]; then
    echo "kept $LEGACY_APPIMAGE: still used by pid $pids"
  else
    rm -f "$LEGACY_APPIMAGE" "$LEGACY_APPIMAGE".part.*
    echo "removed $LEGACY_APPIMAGE"
  fi
fi
