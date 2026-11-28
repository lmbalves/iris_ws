IRIS AUV simulation workspace (ROS 2 Lyrical)
=============================================

A colcon workspace whose four repositories are git submodules, so this parent repo
pins the exact commit of each. Cloning it reproduces a known-good combination:

| submodule | what it is |
|---|---|
| `stonefish/` | Stonefish simulation library 1.6.1 (fork of upstream v1.6). Built and installed system-wide, not a colcon package. |
| `src/stonefish_ros2/` | ROS 2 interface for Stonefish 1.6.1, ported to Lyrical. |
| `src/iris_stonefish/` | The IRIS AUV model, scenarios and launch files. |
| `src/iris_control/` | Pilots, thruster allocation, tag ranging. |

Tested on Ubuntu 26.04 with ROS 2 Lyrical Luth and Stonefish 1.6.1.
Ubuntu 24.04 / ROS 2 Jazzy is not supported.

Requirements
------------

Ubuntu 26.04, and either ROS 2 Lyrical already installed or sudo available to
install it. `setup_sim.sh` covers the rest.

Setup
-----

    git clone --recurse-submodules git@github.com:lmbalves/iris_ws.git
    cd iris_ws
    ./setup_sim.sh

If the clone was made without `--recurse-submodules`, `setup_sim.sh` initialises
them (or run `git submodule update --init --recursive`).

What `setup_sim.sh` does, in order: installs ROS 2 Lyrical and the build
dependencies if missing; initialises and updates the submodules to the pinned
commits; configures, builds and installs Stonefish; then runs `rosdep` and
`colcon build`.

    ./setup_sim.sh              full setup; safe to re-run
    ./setup_sim.sh --check      report what is present; changes nothing
    ./setup_sim.sh --no-sudo    skip the steps that need root
    ./setup_sim.sh --help

Running
-------

    source install/setup.bash
    ros2 launch iris_stonefish iris_acoustic_full.launch.py

Headless (no window, no GPU needed), e.g. for control tests or scripted runs:

    ros2 launch iris_stonefish iris_acoustic_full_nogpu.launch.py

Mass model check (CG, CB, inertia and the placement of every part, as Stonefish
builds them):

    ros2 run iris_stonefish iris_mass_properties \
        "$(ros2 pkg prefix iris_stonefish)/share/iris_stonefish/data/" <scenario.scn> 40

The scenario must use plain include paths (`$(find ...)` is resolved by
stonefish_ros2, not by this tool), and the data path needs the trailing slash.

Working with the submodules
---------------------------

Build artefacts (`build/`, `install/`, `log/`) are ignored.

To change one of the submodules, work in it as a normal repository, commit and
push there, then record the new commit in the parent:

    cd src/iris_stonefish
    git add -A && git commit -m "..." && git push
    cd ../..
    git add src/iris_stonefish && git commit -m "Update iris_stonefish to <sha>"

To take the latest of every submodule instead of the pin:

    git submodule update --remote --merge

Stonefish must match the version stonefish_ros2 requires (1.6.1). `stonefish_ros2`
uses `find_package(Stonefish REQUIRED 1.6.1)`, which is an exact match.

A note on the Stonefish install
-------------------------------

Upstream's `install()` rules use an absolute `${CMAKE_INSTALL_PREFIX}` as the
destination, so `cmake --install --prefix` and `DESTDIR` are silently ignored: the
prefix has to be set when CMake configures. `setup_sim.sh` therefore uses its own
`stonefish/build-usr-local` directory configured for `/usr/local`, with
`sudo cmake --install`. Installing with `--prefix` alone copies only the shared
library and sends the headers elsewhere.
