#!/usr/bin/env bash
# IRIS Stonefish simulation setup for Ubuntu 26.04 / ROS 2 Lyrical.
#
# Brings up a complete working simulation from nothing: installs ROS 2 and the
# build dependencies, clones the four repositories (pulling them when they are
# already there), builds and installs the Stonefish library, then builds the
# workspace.
#
#   ./setup_sim.sh              full setup, safe to re-run (pulls and rebuilds)
#   ./setup_sim.sh --check      report what is present and what is missing, change nothing
#   ./setup_sim.sh --no-sudo    skip the steps that need root (ROS 2, apt packages,
#                               installing Stonefish system-wide)
#
# Layout:
#   <ws>/stonefish         Stonefish library, a submodule (built in <ws>/stonefish/build-usr-local)
#   <ws>/src               this workspace: stonefish_ros2, iris_stonefish, iris_control submodules
#
# The four repositories are git submodules of this one, so the parent repo pins the
# exact commit of each. This script initialises and updates them rather than
# cloning from URLs: a fresh clone of the parent reproduces a known-good set.
#   git clone --recurse-submodules <parent-url>
# Override STONEFISH_DIR only to build a Stonefish checkout kept elsewhere.
#
# The versions must match: Stonefish and stonefish_ros2 are the same release
# (1.6.1), and stonefish_ros2 requires exactly that Stonefish version.
set -euo pipefail

ROS_DISTRO_NAME=lyrical
WS="${IRIS_WS:-$(cd "$(dirname "$0")" && pwd)}"
# The Stonefish submodule lives inside the workspace.
STONEFISH_DIR="${STONEFISH_DIR:-$WS/stonefish}"

# Only used to say where the submodules point, since the submodule URLs live in
# .gitmodules and are the source of truth.
SUBMODULES="stonefish src/stonefish_ros2 src/iris_stonefish src/iris_control"

CHECK_ONLY=0
ALLOW_SUDO=1
for arg in "$@"; do
  case "$arg" in
    --check)    CHECK_ONLY=1 ;;
    --no-sudo)  ALLOW_SUDO=0 ;;
    -h|--help)  # Print the leading comment block verbatim: stop at the first line
                # after it that is not a comment, instead of a hard-coded line count
                # that silently truncates the help whenever the header grows.
                awk 'NR>1 && /^#/ {sub(/^# ?/, ""); print; next} NR>1 {exit}' "$0"
                exit 0 ;;
    *) echo "unknown argument: $arg (try --help)" >&2; exit 2 ;;
  esac
done

say()  { printf '\n=== %s\n' "$*"; }
info() { printf '  %s\n' "$*"; }
warn() { printf '  WARNING: %s\n' "$*" >&2; }
die()  { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

have() { command -v "$1" >/dev/null 2>&1; }

as_root() {
  if [ "$ALLOW_SUDO" -eq 0 ]; then
    warn "skipping (needs root): $*"
    return 1
  fi
  sudo "$@"
}

# Initialise and update the submodules. The parent repo pins each commit, so this
# checks out exactly what was tested instead of whatever a branch happens to hold.
# `submodule update` leaves a submodule with local commits or uncommitted changes
# alone when it cannot fast-forward, so it does not eat work. That case is warned.
sync_submodules() {
  if [ ! -f "$WS/.gitmodules" ]; then
    die "$WS is not the parent repository (no .gitmodules); clone it with --recurse-submodules"
  fi
  info "initialising submodules"
  git -C "$WS" submodule init
  info "updating submodules to the pinned commits"
  if ! git -C "$WS" submodule update --recursive; then
    warn "some submodules did not update (local commits?); they are left as they are"
  fi
  # Report a submodule that is not at the commit the parent pins, since that
  # silently changes what gets built.
  local path pinned actual
  while read -r path; do
    [ -n "$path" ] || continue
    pinned="$(git -C "$WS" ls-tree HEAD "$path" | awk '{print substr($3,1,7)}')"
    actual="$(git -C "$WS/$path" rev-parse --short HEAD 2>/dev/null)"
    if [ -n "$pinned" ] && [ "$pinned" != "$actual" ]; then
      warn "$path is at $actual but the parent pins $pinned"
    fi
  done < <(git -C "$WS" config --file .gitmodules --get-regexp '^submodule\..*\.path$' | awk '{print $2}')
}

# --- reporting ------------------------------------------------------------
check() {
  say "Status"
  if [ -f "/opt/ros/$ROS_DISTRO_NAME/setup.bash" ]; then
    info "ROS 2 $ROS_DISTRO_NAME: installed"
  else
    info "ROS 2 $ROS_DISTRO_NAME: MISSING"
  fi
  for pkg in build-essential cmake git libglm-dev libsdl2-dev libfreetype-dev libopengl-dev; do
    if dpkg -s "$pkg" >/dev/null 2>&1; then info "$pkg: installed"; else info "$pkg: MISSING"; fi
  done
  for d in "$STONEFISH_DIR" "$WS/src/stonefish_ros2" "$WS/src/iris_stonefish" "$WS/src/iris_control"; do
    if [ -d "$d/.git" ] || [ -f "$d/.git" ]; then
      info "$(basename "$d"): $(git -C "$d" rev-parse --short HEAD 2>/dev/null) $(git -C "$d" branch --show-current 2>/dev/null)"
    else
      info "$(basename "$d"): MISSING ($d)"
    fi
  done
  if [ -f /usr/local/include/Stonefish/version.h ]; then
    info "installed Stonefish: $(grep -o '"[0-9.]*"' /usr/local/include/Stonefish/version.h | head -1)"
  else
    info "installed Stonefish: MISSING from /usr/local"
  fi
  if [ -d "$WS/install" ]; then info "workspace built: yes"; else info "workspace built: no"; fi
}

if [ "$CHECK_ONLY" -eq 1 ]; then
  check
  exit 0
fi

# --- 1. ROS 2 -------------------------------------------------------------
say "ROS 2 $ROS_DISTRO_NAME"
if [ -f "/opt/ros/$ROS_DISTRO_NAME/setup.bash" ]; then
  info "already installed"
else
  as_root apt update || die "cannot install ROS 2 without root; re-run with sudo available or install ROS 2 by hand"
  as_root apt install -y software-properties-common curl
  as_root add-apt-repository -y universe
  # The GitHub API call is allowed to fail here: under `set -e` a failing pipeline
  # inside a command substitution aborts the script, which would make the check on
  # the next line unreachable. `|| true` lets it fall through to the explicit die.
  ROS_APT_SOURCE_VERSION="$(curl -fsSL https://api.github.com/repos/ros-infrastructure/ros-apt-source/releases/latest \
    | grep -F '"tag_name"' | awk -F'"' '{print $4}' || true)"
  [ -n "$ROS_APT_SOURCE_VERSION" ] || die "could not determine the ros-apt-source version (no network?)"
  . /etc/os-release
  codename="${UBUNTU_CODENAME:-${VERSION_CODENAME}}"
  curl -fsSL -o /tmp/ros2-apt-source.deb \
    "https://github.com/ros-infrastructure/ros-apt-source/releases/download/${ROS_APT_SOURCE_VERSION}/ros2-apt-source_${ROS_APT_SOURCE_VERSION}.${codename}_all.deb"
  as_root dpkg -i /tmp/ros2-apt-source.deb
  as_root apt update
  as_root apt install -y "ros-${ROS_DISTRO_NAME}-desktop" ros-dev-tools
fi

# --- 2. Build dependencies ------------------------------------------------
say "Build dependencies"
as_root apt install -y build-essential cmake git libglm-dev libsdl2-dev libfreetype-dev libopengl-dev || true

# --- 3. Submodules --------------------------------------------------------
say "Submodules"
sync_submodules
# The Stonefish submodule sits at the workspace root and contains a CMakeLists.txt,
# so colcon treats it as another (plain cmake) package unless it is marked. Created
# here so a fresh clone is correct without anyone having to remember it. The
# `--base-paths src` on the build below covers the case where it is missing.
if [ -d "$STONEFISH_DIR" ] && [ ! -e "$STONEFISH_DIR/COLCON_IGNORE" ]; then
  : > "$STONEFISH_DIR/COLCON_IGNORE"
  info "marked $STONEFISH_DIR with COLCON_IGNORE"
fi

# --- 4. Stonefish library -------------------------------------------------
say "Stonefish"
# Upstream's install() rules use an absolute ${CMAKE_INSTALL_PREFIX} as the
# destination, so `cmake --install --prefix` and DESTDIR are ignored: the prefix
# has to be set at configure time or the headers land in the wrong place.
#
# A build directory of this script's own, not ~/stonefish/build: that path may
# belong to whatever else configured it (a staging prefix, an IDE, a previous
# install), and this script must not reuse or reset someone else's cache.
build_dir="$STONEFISH_DIR/build-usr-local"
mkdir -p "$build_dir"
if [ ! -f "$build_dir/CMakeCache.txt" ]; then
  info "configuring (prefix /usr/local)"
  cmake -S "$STONEFISH_DIR" -B "$build_dir" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local
elif grep -q '^CMAKE_INSTALL_PREFIX:PATH=/usr/local$' "$build_dir/CMakeCache.txt"; then
  info "reusing this script's configured build directory"
else
  # Only ever this script's own directory, so clearing its cache is safe.
  warn "this script's build cache has a different install prefix; reconfiguring for /usr/local"
  rm -f "$build_dir/CMakeCache.txt"
  cmake -S "$STONEFISH_DIR" -B "$build_dir" -DCMAKE_BUILD_TYPE=Release -DCMAKE_INSTALL_PREFIX=/usr/local
fi
info "building (this takes a few minutes)"
cmake --build "$build_dir" -j"$(nproc)"
as_root cmake --install "$build_dir" && as_root ldconfig \
  || warn "Stonefish not installed system-wide; the workspace build will only work if it is installed elsewhere"

# --- 5. Workspace dependencies and build ----------------------------------
say "Workspace: $WS"
set +u; . "/opt/ros/$ROS_DISTRO_NAME/setup.bash"; set -u
if [ ! -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
  as_root rosdep init || true
fi
# rosdep update fails with "rosdep has not yet been initialized" (exit 1) when the
# sources directory is missing, which is the case on a fresh machine under
# --no-sudo: rosdep init was skipped, so there is nothing to update. It must not
# abort the run. It only fills a local cache, so skipping it is harmless when
# the packages are already installed.
if [ -f /etc/ros/rosdep/sources.list.d/20-default.list ]; then
  rosdep update || warn "rosdep update failed; continuing"
else
  warn "skipping (rosdep not initialised, needs root): rosdep update"
fi
# rosdep install -y installs packages with apt, so it needs root. Under
# --no-sudo it is skipped like the other root steps instead of failing.
if [ "$ALLOW_SUDO" -eq 1 ]; then
  rosdep install --from-paths "$WS/src" --ignore-src -y
else
  warn "skipping (needs root): rosdep install --from-paths src --ignore-src -y"
fi
cd "$WS"
info "building"
# --base-paths src: the Stonefish submodule sits at the workspace root and has a
# CMakeLists.txt, so a bare `colcon build` would treat it as a second, plain-cmake
# package and build it again alongside the library install. Only src/ holds the
# colcon packages.
colcon build --base-paths src --symlink-install --cmake-args -DCMAKE_BUILD_TYPE=Release

say "Done"
cat <<EOF
  Launch:   cd "$WS" && source install/setup.bash
            ros2 launch iris_stonefish iris_acoustic_full.launch.py
  Headless: ros2 launch iris_stonefish iris_acoustic_full_nogpu.launch.py
  Mass model: ros2 run iris_stonefish iris_mass_properties \\
            "\$(ros2 pkg prefix iris_stonefish)/share/iris_stonefish/data/" <scenario.scn> 40

  Re-running this script pulls every repository and rebuilds. --check reports
  what is present without changing anything.
EOF
