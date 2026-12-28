#!/usr/bin/env bash
# shellcheck shell=bash
set -eu

if [[ $# -lt 2 || -z $1 || -z $2 ]]; then
	printf 'Usage: %s LOAD FLATPAK_QUERY [ARGUMENT ...]\n' "$0" >&2
	exit 2
fi
load=$1
shift

if [[ $OSTYPE == darwin* ]]; then
	processes=(ps -A -r -o)
	cpu_column=
else
	processes=(ps --sort=-pcpu -e -o)
	cpu_column=,psr
fi

section() { printf '\n== %s ==\n' "$1"; }
# Optional probes must not prevent the rest of the report from running
probe() { "$@" </dev/null 2>/dev/null || :; }

section system
probe hostnamectl
printf 'session=%s desktop=%s\n' "${XDG_SESSION_TYPE-unknown}" "${XDG_CURRENT_DESKTOP-unknown}"
printf 'kernel=%s\n' "$(uname -r)"
probe rpm-ostree status
probe bootc status

section graphics
probe lspci -nnk -d ::03xx
if [[ -d /dev/dri ]]; then probe ls -l /dev/dri; fi
probe lsmod | grep -Ei '^(nvidia|nouveau|amdgpu|i915)' || :
for device in /sys/class/drm/card[0-9]/device; do
	[[ -d $device ]] || continue
	printf '%s vendor=%s device=%s\n' "$device" "$(probe cat "$device/vendor")" "$(probe cat "$device/device")"
done
probe nvidia-smi
probe rpm -qa | grep -Ei '^(nvidia|kmod-nvidia|akmod-nvidia|xorg-x11-nvidia|libnvidia|libva-nvidia|libva-utils|egl-wayland|ublue-os-nvidia|vulkan-loader|vulkan-tools)' | LC_ALL=C sort

section graphics-apis
probe glxinfo -B
probe eglinfo -B
probe vainfo --display wayland
if command -v vulkaninfo >/dev/null; then
	probe vulkaninfo --summary
else
	echo 'vulkaninfo not available'
fi

section flatpak-gl
if command -v flatpak >/dev/null; then
	probe flatpak --gl-drivers
	# The workstation bundle supplies the GJS runtime query as an argv array
	probe "$@"
fi

section power
probe powerprofilesctl get
for path in /sys/devices/system/cpu/cpu0/cpufreq/{scaling_governor,energy_performance_preference}; do
	if [[ -r $path ]]; then printf '%s=%s\n' "$path" "$(<"$path")"; fi
done

section pressure
probe uptime
probe free -h
probe systemd-inhibit --list --no-pager
if [[ -r /proc/meminfo ]]; then
	memory=$(LC_ALL=C awk '
		/^MemTotal:/ { total = $2 }
		/^MemFree:/ { available = $2 }
		/^MemAvailable:/ { available = $2; exit }
		END { printf "%.1f", (1 - available / total) * 100 }
	' /proc/meminfo)
else
	memory=$(vm_stat | LC_ALL=C awk -v total="$(sysctl -n hw.memsize)" '
		/page size of/ { size = $8 }
		/^Pages (free|speculative):/ { free += $3 }
		END { printf "%.1f", (1 - free * size / total) * 100 }
	')
fi
printf 'load=%s memory_used=%s%%\n' "$load" "$memory"

section failed-units
probe systemctl --failed --no-pager
probe systemctl --user --failed --no-pager

section gnome
probe gsettings get org.gnome.shell enabled-extensions
probe gnome-extensions list --enabled
probe journalctl --user -b --no-pager -p warning..alert |
	grep -Ei 'gnome-shell|mutter|extension|clutter|st_widget|g_closure|gpu|egl|vulkan|wayland' | tail -n 80

section chromium
probe "${processes[@]}" pid,ppid,pcpu,pmem,comm,args |
	grep -Ei -m 40 '[h]elium|[c]hrom|[e]lectron|[d]iscord' || :

section kernel-gpu
probe journalctl -k -b --no-pager |
	grep -Ei 'nouveau|nvidia|amdgpu|i915|drm|gpu|xid|timeout|hang|stall|firmware' | tail -n 120

section hot-processes
probe "${processes[@]}" "pid,ppid,ni,pri${cpu_column},pcpu,pmem,comm,args" | head -n 30
