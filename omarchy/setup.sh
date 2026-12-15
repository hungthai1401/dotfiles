#!/bin/bash
# Set up an Omarchy machine on top of Omarchy's own install. Safe to run again:
# every step skips what is already in place.
#
#   omarchy/setup.sh               all steps, in order
#   omarchy/setup.sh ibus fonts    only these steps
#
# Steps: packages tools mise ai paseo tailscale ibus shell ufw awake docker datagrip
#        chromium helium fonts bar autostart nouveau
#
# Named setup.sh, not install.sh, so the macOS fresh.sh (which runs every
# */install.sh) leaves it alone. Files this replaces in ~ go to the Trash.
set -euo pipefail

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
backup="$(dirname "$dir")/backup"
trash="${XDG_DATA_HOME:-$HOME/.local/share}/Trash/files/omarchy-setup-$(date +%Y%m%d-%H%M%S)"
# Omarchy's text size in px: shell and GTK at 14, terminals at 14 * 9/12 = 11pt.
text_size=14
# foot, the default terminal, runs larger than the others.
foot_font_size=13
# Coding agents the ai step offers, by the names `omarchy install ai cli` takes.
# ai_default starts ticked in the menu. AI_AGENTS="claude codex" skips the menu
# and installs those; AI_AGENTS=none installs none.
ai_agents=(claude codex opencode copilot cursor-agent amp crush grok)
ai_default=claude,codex

[ -d /usr/share/omarchy ] || {
	echo 'This is not an Omarchy machine.' >&2
	exit 1
}

say() { printf '\n==> %s\n' "$*"; }

# Moves ~/$1 into the Trash, if it exists.
set_aside() {
	[ -e "$HOME/$1" ] || [ -L "$HOME/$1" ] || return 0
	mkdir -p "$trash/$(dirname "$1")"
	mv "$HOME/$1" "$trash/$1"
	echo "moved the old ~/$1 to $trash"
}

# ~/.config/$1 becomes a symlink to config/$1 here, so edits land in the repo.
link_config() {
	local home=".config/$1" src="$dir/config/$1"
	[ "$(readlink "$HOME/$home" || true)" != "$src" ] || return 0
	if cmp -s "$src" "$HOME/$home"; then rm "$HOME/$home"; else set_aside "$home"; fi
	mkdir -p "$(dirname "$HOME/$home")"
	ln -s "$src" "$HOME/$home"
	echo "linked ~/$home"
}

# Copies config/$1 to ~/.config/${2:-$1}. For files that Omarchy or the app
# rewrites in place, which would turn a symlink back into a plain file.
copy_config() {
	copy_file "$dir/config/$1" ".config/${2:-$1}"
}

# Copies $1 to ~/$2 unless they match, setting the old ~/$2 aside.
copy_file() {
	local src=$1 home=$2
	! cmp -s "$src" "$HOME/$home" || return 0
	set_aside "$home"
	mkdir -p "$(dirname "$HOME/$home")"
	cp "$src" "$HOME/$home"
	echo "copied ~/$home"
}

# The backup repo stores some files encrypted (transcrypt).
backup_ready() {
	if [ ! -d "$backup/.git" ]; then
		echo "Clone the backup repo to $backup first (see omarchy/README.md); skipping." >&2
		return 1
	fi
	if [ "$(head -c 10 "$backup/.zshrc")" = U2FsdGVkX1 ]; then
		echo "$backup is still encrypted; run $backup/scripts/crypt init first; skipping." >&2
		return 1
	fi
}

# Clones $1 into $2 unless $2 is already a clone. backup/scripts/omarchy restore
# creates ~/.oh-my-zsh/custom before Oh My Zsh is cloned, so a $2 that exists
# gets the clone merged in, keeping the files already there.
clone_once() {
	local t
	[ ! -d "$2/.git" ] || return 0
	if [ ! -d "$2" ]; then
		git clone --depth 1 "$1" "$2"
		return
	fi
	t=$(mktemp -d)
	git clone --depth 1 "$1" "$t/repo"
	cp -r --update=none "$t/repo/." "$2/"
	rm -rf "$t"
}

step_packages() {
	say 'Packages'
	# fzf ships with Omarchy, but .zshrc's fzf plugin needs it, so it is listed here too.
	sudo pacman -S --needed --noconfirm zsh fzf the_silver_searcher tinyxxd glab gitleaks pass kubectl helm ibus
	# Dev CLIs on top of what Omarchy ships (jq, ripgrep, fd, bat, eza, lazygit...).
	sudo pacman -S --needed --noconfirm go-yq github-cli lazydocker ast-grep go yarn k9s uv \
		yaml-language-server openfortivpn git-delta shellcheck shfmt httpie jless sd direnv \
		entr watchexec hyperfine wget lsof strace bind mtr traceroute ncdu duf \
		kubectx stern
	# Apps from Omarchy's own repo and Arch. Coding agents are the ai step.
	sudo pacman -S --needed --noconfirm helium-browser-bin zed omazed neovim mpv moonlight-qt \
		freerdp fuse2 udiskie openbsd-netcat ttf-ia-writer
	# Omarchy may already have noto-fonts-cjk-vf, which provides noto-fonts-cjk and
	# conflicts with it; --noconfirm answers no to the swap and the install fails.
	pacman -T noto-fonts-cjk >/dev/null || sudo pacman -S --needed --noconfirm noto-fonts-cjk
	yay -S --needed --noconfirm --answerdiff None --answerclean None datagrip datagrip-jre debtap
	# Vikey left the AUR; vikey.app publishes the Arch package (sha256 pinned).
	if ! pacman -Q vikey >/dev/null 2>&1; then
		local v=1.0.31-1 t
		t=$(mktemp -d)
		curl -fsSL "https://vikey.app/downloads/vikey-$v-x86_64.pkg.tar.zst" -o "$t/vikey-$v-x86_64.pkg.tar.zst"
		echo "47e8fdd477563b60bc7b48695e66904b1c6bcf8ccbfd385ffaa8c2b67bc84c19  $t/vikey-$v-x86_64.pkg.tar.zst" | sha256sum -c --quiet
		sudo pacman -U --needed --noconfirm "$t/vikey-$v-x86_64.pkg.tar.zst"
		rm -r "$t"
	fi
}

step_tools() {
	say 'Tools in ~/.local/bin'
	mkdir -p "$HOME/.local/bin"
	if ! command -v transcrypt >/dev/null; then
		local t
		t=$(mktemp)
		curl -fsSL https://raw.githubusercontent.com/elasticdog/transcrypt/v2.3.2/transcrypt -o "$t"
		echo "d4723d29cee8781de6fa83e5ad2817ad81241674fb4159db6452c1ce9d4b0253  $t" | sha256sum -c --quiet
		install -m 755 "$t" "$HOME/.local/bin/transcrypt"
		rm "$t"
	fi
	# Same installer as ai/install.sh; it also adds dcg's Claude Code hook.
	command -v dcg >/dev/null ||
		curl -fsSL "https://raw.githubusercontent.com/Dicklesworthstone/destructive_command_guard/main/install.sh?$(date +%s)" | bash -s -- --easy-mode
}

step_mise() {
	say 'mise tools'
	# mise use -g writes through the symlink, so new tools land in the repo.
	link_config mise/config.toml
	mise install
}

step_ai() {
	say 'AI coding agents'
	local picked a
	if [ -n "${AI_AGENTS:-}" ]; then
		picked=${AI_AGENTS//none/}
	else
		picked=$(gum choose --no-limit --selected="$ai_default" \
			--header 'Coding agents to install (space toggles, enter confirms)' "${ai_agents[@]}") || return 0
	fi
	for a in $picked; do
		if omarchy-install-ai-cli --check "$a" >/dev/null 2>&1; then
			echo "$a is already installed"
			continue
		fi
		# Omarchy's installer also sets up the account switcher, herdr hooks and a launcher.
		omarchy-install-ai-cli "$a"
	done
}

step_paseo() {
	say 'Paseo desktop app'
	# From the hungthai1401/app releases, extracted under ~/Applications/Paseo.
	# Run omarchy/install-paseo.sh again to update it.
	[ ! -e "$HOME/Applications/Paseo/current" ] || {
		echo 'Paseo is already installed'
		return 0
	}
	"$dir/install-paseo.sh"
}

step_tailscale() {
	say 'Tailscale'
	# Omarchy's installer also sets the operator, Taildrop and the bar item.
	omarchy-runs-tailscale || omarchy-install-service-tailscale
}

step_ibus() {
	say 'IBus with Vikey instead of Fcitx5'
	link_config environment.d/95-ibus.conf
	link_config uwsm/env.d/60-ibus
	copy_config systemd/user/ibus-daemon.service
	[ -e "$HOME/.config/vikey/settings.json" ] || copy_config vikey/settings.json
	systemctl --user daemon-reload
	systemctl --user mask omarchy-fcitx5.service
	systemctl --user enable ibus-daemon.service
	dconf write /desktop/ibus/general/preload-engines "['vikey', 'xkb:us::eng']"
	echo 'Log out and back in for the input method to change.'
}

step_shell() {
	say 'zsh with Oh My Zsh'
	backup_ready || return 0
	local custom="$HOME/.oh-my-zsh/custom" f
	clone_once https://github.com/ohmyzsh/ohmyzsh.git "$HOME/.oh-my-zsh"
	clone_once https://github.com/zsh-users/zsh-autosuggestions "$custom/plugins/zsh-autosuggestions"
	clone_once https://github.com/zsh-users/zsh-syntax-highlighting.git "$custom/plugins/zsh-syntax-highlighting"
	clone_once https://github.com/jessarcher/zsh-artisan.git "$custom/plugins/artisan"
	clone_once https://github.com/dracula/zsh.git "$custom/themes/dracula-zsh"
	ln -sfn "$custom/themes/dracula-zsh/dracula.zsh-theme" "$custom/themes/dracula.zsh-theme"
	ln -sfn "$custom/themes/dracula-zsh/lib" "$custom/themes/lib"
	for f in "$backup"/.oh-my-zsh/custom/*.zsh; do
		ln -sfn "$f" "$custom/$(basename "$f")"
	done
	# Not .zshenv: it sources ~/.cargo/env unconditionally.
	for f in .zshrc .zprofile; do
		[ "$(readlink "$HOME/$f" || true)" = "$backup/$f" ] && continue
		set_aside "$f"
		ln -s "$backup/$f" "$HOME/$f"
	done
	[ "$(getent passwd "$USER" | cut -d: -f7)" = /usr/bin/zsh ] || chsh -s /usr/bin/zsh
}

step_ufw() {
	say 'Firewall'
	local nic lan
	sudo ufw allow 41641/udp comment tailscale
	sudo ufw allow in on tailscale0 to any port 6767 proto tcp comment paseo-tailscale
	# Paseo from the local network this machine is on.
	nic=$(ip -o -4 route show default | awk '{ print $5; exit }')
	lan=$(ip -o -4 route show scope link dev "$nic" | awk '{ print $1; exit }')
	[ -z "$lan" ] || sudo ufw allow from "$lan" to any port 6767 proto tcp comment paseo-lan
}

step_awake() {
	say 'No system sleep'
	# The machine is used remotely (SSH, Paseo over Tailscale), so it must not
	# sleep. This is the file Omarchy itself writes on GB10 machines, so
	# omarchy-sleep-disabled sees it too.
	sudo install -d /etc/systemd/sleep.conf.d
	printf '[Sleep]\nAllowSuspend=no\nAllowHibernation=no\nAllowSuspendThenHibernate=no\nAllowHybridSleep=no\n' |
		sudo tee /etc/systemd/sleep.conf.d/omarchy-sleep-disabled.conf >/dev/null
	printf '[Login]\nHandleSuspendKey=ignore\nHandleSuspendKeyLongPress=ignore\nHandleHibernateKey=ignore\nHandleHibernateKeyLongPress=ignore\nHandleLidSwitch=ignore\nHandleLidSwitchExternalPower=ignore\nHandleLidSwitchDocked=ignore\nIdleAction=ignore\n' |
		sudo tee /etc/systemd/logind.conf.d/30-stay-awake.conf >/dev/null
	# SIGHUP reloads logind without ending the sessions a restart would end.
	sudo systemctl kill -s HUP systemd-logind
}

step_docker() {
	say 'Docker without sudo'
	[[ " $(id -nG) " != *' docker '* ]] || return 0
	sudo usermod -aG docker "$USER"
	echo 'Reboot for the docker group to apply (the systemd user manager keeps the old groups).'
}

step_datagrip() {
	say 'DataGrip'
	local version cfg old
	version=$(jq -r .dataDirectoryName /opt/datagrip/product-info.json)
	cfg="$HOME/.config/JetBrains/$version"
	# Settings from the macOS backup, once, into a config dir DataGrip has not made yet.
	if [ ! -e "$cfg" ] && backup_ready; then
		old=$(find "$backup/Library/Application Support/JetBrains" -maxdepth 1 -name 'DataGrip*' | sort -V | tail -1)
		mkdir -p "$cfg"
		cp -a "$old/." "$cfg/"
		chmod 600 "$cfg/datagrip.key"
		[ -e "$HOME/DataGripProjects" ] || cp -a "$backup/DataGripProjects" "$HOME/DataGripProjects"
		grep -rlIZ '/Users/' "$cfg" "$HOME/DataGripProjects" | xargs -0 -r sed -i -E \
			-e "s#/Users/[^/\"<]+/Library/Application Support/JetBrains/DataGrip[0-9.]+#$cfg#g" \
			-e "s#/Users/[^/\"<]+#$HOME#g"
		echo "restored settings from $old"
	fi
	# Run under XWayland: IBus only reaches Java apps through XIM.
	copy_config JetBrains/datagrip64.vmoptions "JetBrains/$version/datagrip64.vmoptions"
	# The keymap is per OS. The macOS one is Cmd-based, and Super belongs to Hyprland.
	[ -e "$cfg/options/linux/keymap.xml" ] || copy_config JetBrains/keymap.xml "JetBrains/$version/options/linux/keymap.xml"
	[ -d "$HOME/.local/share/JetBrains/$version/keymap-vscode" ] ||
		/opt/datagrip/bin/datagrip.sh installPlugins com.intellij.plugins.vscodekeymap
}

step_chromium() {
	say 'Chromium under XWayland'
	# IBus reaches X11 apps through XIM. On Wayland, Chromium with --gtk-version=4
	# still got no Vikey input on Hyprland.
	sed -i -E -e 's/^--ozone-platform(-hint)?=wayland$/--ozone-platform\1=x11/' \
		-e '/^--gtk-version=4$/d' "$HOME/.config/chromium-flags.conf"
}

step_helium() {
	say 'Helium as the default browser, under XWayland'
	[ -e /usr/share/applications/helium.desktop ] || {
		echo 'Helium is not installed; run the packages step first; skipping.' >&2
		return 0
	}
	# Same reason as chromium: Vikey only reaches it through XIM. Under XWayland
	# Helium draws at GDK_SCALE (2 on a Retina screen), which is too small on a
	# 1080p screen at scale 1, so only there it gets a 1.2 scale factor. The flag
	# overrides GDK_SCALE, so it must stay off denser screens. Over SSH GDK_SCALE
	# is not in the environment; the session's systemd environment has it.
	local scale t
	scale=${GDK_SCALE:-$(systemctl --user show-environment 2>/dev/null | sed -n 's/^GDK_SCALE=//p')}
	t=$(mktemp)
	cp "$dir/config/helium-browser-flags.conf" "$t"
	[ "$scale" != 1 ] || echo '--force-device-scale-factor=1.2' >>"$t"
	copy_file "$t" .config/helium-browser-flags.conf
	rm "$t"
	# omarchy default browser has no helium option; this is what it runs.
	env -u BROWSER XDG_CURRENT_DESKTOP= xdg-settings set default-web-browser helium.desktop
	# Helium replaces the Google Chrome Omarchy installs. Web apps follow the
	# default browser (omarchy-launch-webapp accepts helium), so nothing needs it.
	# Omarchy's remover also drops chrome-flags.conf and its /etc/opt/chrome
	# policies, skips what is already gone, and leaves a non-Chrome default alone.
	omarchy-remove-browser chrome
}

step_fonts() {
	say "Text size $text_size px, foot at $foot_font_size pt"
	# Sets the shell's base size, GTK scaling and every terminal's font size.
	omarchy-display-text-size "$text_size"
	sed -i -E "s/^(font=[^:]*):size=[0-9.]+$/\1:size=$foot_font_size/" "$HOME/.config/foot/foot.ini"
}

step_bar() {
	say 'Top bar'
	copy_config omarchy/shell.json
}

step_autostart() {
	say 'Autostart'
	local f="$HOME/.config/hypr/autostart.lua"
	# Guong Than, the company app (see README: installed by hand).
	command -v guongthan >/dev/null || return 0
	grep -q 'guongthan' "$f" && return 0
	printf '\no.launch_on_start("guongthan --background")\n' >>"$f"
	echo "added guongthan to ~/.config/hypr/autostart.lua"
}

step_nouveau() {
	say 'nouveau cursor'
	local f="$HOME/.config/hypr/looknfeel.lua"
	grep -q '^nouveau ' /proc/modules || return 0
	grep -q no_hardware_cursors "$f" && return 0
	cat >>"$f" <<'EOF'

-- nouveau does not display the hardware cursor plane on many older NVIDIA GPUs,
-- leaving the pointer invisible on the physical display. Render it in software.
hl.config({
  cursor = {
    no_hardware_cursors = true,
  },
})
EOF
}

steps=(packages tools mise ai paseo tailscale ibus shell ufw awake docker datagrip chromium helium fonts bar autostart nouveau)
[ $# -eq 0 ] || steps=("$@")
for s in "${steps[@]}"; do
	declare -F "step_$s" >/dev/null || {
		echo "No such step: $s" >&2
		exit 2
	}
done
for s in "${steps[@]}"; do "step_$s"; done
[ ! -d "$trash" ] || printf '\nReplaced files are in %s\n' "$trash"
