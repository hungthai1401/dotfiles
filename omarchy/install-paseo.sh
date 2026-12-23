#!/usr/bin/env bash
# Install the Paseo desktop app from the hungthai1401/app releases.
#
# Usage: install-paseo.sh [tag]      e.g. install-paseo.sh v0.22.4-1
#   no tag -> latest release of $PASEO_REPO
#
# The release AppImage goes to $PASEO_APPIMAGE (default
# ~/Applications/Paseo-<arch>.AppImage, the asset's own name) and the launcher
# runs that file. Fork builds then update themselves from the same releases:
# electron-updater overwrites the file in place. It only does that when the app
# starts from the AppImage file, which sets $APPIMAGE; an extracted copy checks,
# finds no updater, and reports that it is up to date. Rerunning the script
# installs the latest release, or the given tag, if the file differs from it.
# An older tag only sticks with updates set to Off in Paseo's settings.
#
# Launcher flags: --ozone-platform=x11, because IBus (Vikey) only reaches
# Electron through XWayland on Hyprland. Under XWayland Paseo draws at
# GDK_SCALE, which is too small on a 1080p screen at scale 1, so only there it
# also gets --force-device-scale-factor=1.2, the same rule as Helium in
# setup.sh. Paseo adds --class=Paseo itself.
#
# The old layout goes once nothing runs from it: builds extracted under
# ~/Applications/Paseo, the single-file ~/Applications/Paseo.AppImage, and
# ~/.config/paseo-flags.conf. Quitting the app leaves its daemon running, and
# the next launch reuses that daemon even from another build, so a daemon from
# an extracted build is stopped first; that ends running agents. Quit the app
# before running this.
set -euo pipefail

REPO="${PASEO_REPO:-hungthai1401/app}"
OLD_DIR="$HOME/Applications/Paseo"
LEGACY_APPIMAGE="$HOME/Applications/Paseo.AppImage"
OLD_FLAGS_FILE="$HOME/.config/paseo-flags.conf"
DESKTOP_FILE="$HOME/.local/share/applications/paseo.desktop"

for cmd in curl jq sha256sum; do
  command -v "$cmd" >/dev/null || { echo "missing dependency: $cmd" >&2; exit 1; }
done

case "$(uname -m)" in
  x86_64) arch=x86_64 ;;
  aarch64 | arm64) arch=arm64 ;;
  *) echo "unsupported architecture: $(uname -m)" >&2; exit 1 ;;
esac
asset="Paseo-$arch.AppImage"
APPIMAGE_FILE="${PASEO_APPIMAGE:-$HOME/Applications/$asset}"

# One line per process running a Paseo build: pid, executable, command line.
# Matches extracted builds, AppImage mounts and the AppImage runtimes.
paseo_procs() {
  local p exe
  for p in /proc/[0-9]*; do
    exe=$(readlink "$p/exe" 2>/dev/null) || continue
    [[ $exe == */Paseo.bin || $exe == "$APPIMAGE_FILE" || $exe == "$LEGACY_APPIMAGE"* ]] || continue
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
url=$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .browser_download_url' <<<"$release")
digest=$(jq -r --arg n "$asset" '.assets[] | select(.name == $n) | .digest // empty' <<<"$release")
sha=${digest#sha256:}
[[ -n $url ]] || { echo "release $tag has no asset $asset" >&2; exit 1; }

mkdir -p "$(dirname "$APPIMAGE_FILE")"
if [[ -x $APPIMAGE_FILE && -n $sha && $(sha256sum "$APPIMAGE_FILE" | cut -d' ' -f1) == "$sha" ]]; then
  echo "Paseo $tag is already installed at $APPIMAGE_FILE"
else
  echo "downloading $asset ($tag)"
  part=$(mktemp "$APPIMAGE_FILE.part.XXXXXX")
  trap 'rm -f "$part"' EXIT
  curl -fL --progress-bar -o "$part" "$url"
  if [[ -n $sha ]]; then
    echo "$sha  $part" | sha256sum -c --quiet - \
      || { echo "sha256 mismatch for $asset" >&2; exit 1; }
  else
    echo "warning: release has no digest, skipping sha256 check" >&2
  fi
  chmod 755 "$part"
  # A running copy keeps its old inode; the next launch gets this one.
  mv -f "$part" "$APPIMAGE_FILE"
  trap - EXIT
  echo "Paseo $tag installed: $APPIMAGE_FILE"
  [[ -z $(procs_under "$APPIMAGE_FILE") ]] || echo "Paseo is running; restart it to use $tag"
fi

# Over SSH GDK_SCALE is not in the environment; the session's systemd
# environment has it.
scale=${GDK_SCALE:-$(systemctl --user show-environment 2>/dev/null | sed -n 's/^GDK_SCALE=//p')}
flags=--ozone-platform=x11
[[ $scale != 1 ]] || flags+=" --force-device-scale-factor=1.2"

desktop=$(mktemp)
cat >"$desktop" <<EOF
[Desktop Entry]
Name=Paseo
Comment=Paseo desktop app (Electron wrapper)
# Written by install-paseo.sh in the dotfiles repo; the flags are explained there.
Exec=$APPIMAGE_FILE $flags %U
Terminal=false
Type=Application
Icon=Paseo
StartupWMClass=Paseo
MimeType=x-scheme-handler/paseo;
Categories=Development;
EOF
if cmp -s "$desktop" "$DESKTOP_FILE"; then
  rm "$desktop"
else
  mkdir -p "$(dirname "$DESKTOP_FILE")"
  mv "$desktop" "$DESKTOP_FILE"
  chmod 644 "$DESKTOP_FILE"
  echo "wrote $DESKTOP_FILE"
  if command -v update-desktop-database >/dev/null; then
    update-desktop-database "$(dirname "$DESKTOP_FILE")" || true
  fi
fi
echo "launcher flags: $flags"

# The old layout from here on.
stopped=
if [[ -d $OLD_DIR ]]; then
  # A daemon from an extracted build keeps running after the app quits; stop it
  # with the CLI of its own build so the next launch starts it from the AppImage.
  supervisor=$(paseo_procs | awk -F'\t' -v d="$OLD_DIR/" '$3 ~ /^Paseo Supervisor/ && index($2, d) == 1 && !n++ { print $1 }')
  if [[ -n $supervisor ]]; then
    build=$(dirname "$(readlink "/proc/$supervisor/exe")")
    if ui_running; then
      echo "the Paseo daemon runs from $build; quit Paseo and rerun this script" >&2
      exit 1
    fi
    echo "stopping the Paseo daemon running from $build"
    "$build/resources/bin/paseo" daemon stop
    stopped=1
  fi

  # Processes from the stopped build (terminal worker) exit shortly after the
  # daemon; give them a few seconds before cleaning up.
  if [[ -n $stopped ]]; then
    for _ in {1..10}; do
      [[ -z $(procs_under "$OLD_DIR/") ]] && break
      sleep 1
    done
  fi

  for dir in "$OLD_DIR"/*/; do
    dir=${dir%/}
    [[ -L $dir || ! -e $dir/AppRun ]] && continue
    pids=$(procs_under "$dir/" | xargs)
    if [[ -n $pids ]]; then
      echo "kept $dir: still used by pid $pids"
    else
      rm -rf "$dir"
      echo "removed $dir"
    fi
  done
  [[ ! -L $OLD_DIR/current || -e $OLD_DIR/current ]] || rm "$OLD_DIR/current"
  if rmdir "$OLD_DIR" 2>/dev/null; then echo "removed $OLD_DIR"; fi
fi

if [[ -e $LEGACY_APPIMAGE ]]; then
  pids=$(procs_under "$LEGACY_APPIMAGE" | xargs)
  if [[ -n $pids ]]; then
    echo "kept $LEGACY_APPIMAGE: still used by pid $pids"
  else
    rm -f "$LEGACY_APPIMAGE" "$LEGACY_APPIMAGE".part.*
    echo "removed $LEGACY_APPIMAGE"
  fi
fi

if [[ -e $OLD_FLAGS_FILE ]]; then
  rm "$OLD_FLAGS_FILE"
  echo "removed $OLD_FLAGS_FILE; the flags are set in this script now"
fi
