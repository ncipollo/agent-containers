# agent-containers

Containers that run [Claude Code](https://code.claude.com) on a Mac mini using
Apple's [`container`](https://github.com/apple/container) CLI. Each container is
a small Linux VM with a persistent home volume, so logins, shell history, cargo
caches and your `work/` directory survive across runs.

## Containers

| Name   | Contents                                                        |
| ------ | --------------------------------------------------------------- |
| `rust` | Debian, `git`, `gh`, stable Rust toolchain (rustup, clippy, rustfmt, rust-analyzer), build deps (`build-essential`, `pkg-config`, `libssl-dev`, `cmake`), `tmux`, Claude Code |

## One-time setup on the Mac mini

1. Install `container` (macOS 26+) and start it:

   ```sh
   brew install container      # or the pkg from https://github.com/apple/container/releases
   container system start
   ```

2. Clone this repo and build the image:

   ```sh
   git clone <this repo> ~/src/agent-containers
   cd ~/src/agent-containers
   ./agent rust build
   ```

3. Launch once interactively and sign in. Both logins persist in the volume.

   ```sh
   ./agent rust claude
   ```

   Inside Claude run `/login` and pick the claude.ai option. It prints a URL:
   open it on any device, then paste the code back. Remote Control needs a
   claude.ai subscription login, not an API key or `claude setup-token`.

   Then, from a shell in the container (`./agent rust sh`), sign in to GitHub
   and set your git identity:

   ```sh
   gh auth login        # pick HTTPS + "Login with a web browser" (device code)
   git config --global user.name  "Your Name"
   git config --global user.email "you@example.com"
   ```

   `gh` is already configured as git's credential helper, so `git push` over
   HTTPS works after `gh auth login`.

## Day-to-day

Interactive Claude session in the terminal:

```sh
./agent rust claude                 # plain session
./agent rust claude --continue      # any claude flags pass through
```

Claude with Remote Control, so you can drive it from your phone:

```sh
./agent rust remote                 # auto-named session, e.g. agent-rust-brave-otter
./agent rust remote "Fix the parser"   # named session
./agent rust remote 3               # three parallel sessions
./agent rust remote 3 "Fix the parser"   # named "Fix the parser 1".."3"
./agent rust attach                 # see the terminal, press space for the QR code
./agent rust stop                   # shut it down
```

`remote` starts a detached container running `claude --remote-control` inside
tmux, so it keeps running after you close SSH to the Mac mini. Open the Claude
app on your phone, tap **Code**, and pick the session, or scan the QR code from
`attach`. Each parallel session gets its own tmux window (`Ctrl-b n`/`Ctrl-b p` to switch). Detach from tmux with `Ctrl-b d`. While the remote container is up,
`./agent rust claude` and `./agent rust sh` open extra sessions inside it
rather than starting a second VM, because the home volume can only be mounted
by one container at a time.

If you run Claude under your own supervisor (launchd, systemd, a restart
loop), use `remote-fg` instead: it's identical to `remote` but stays in the
foreground and blocks until the container exits, so the supervisor can
restart it. `./agent rust attach` still works against it while it's running.
If the supervisor kills the script (e.g. with a signal it can't forward to
the container), `remote-fg` stops and clears any orphaned leftover container
the next time it starts, rather than refusing to start.

```sh
./agent rust remote-fg               # blocks; supervisor restarts on exit
./agent rust remote-fg 2            # two parallel sessions
```

Other commands:

```sh
./agent rust sh              # bash shell
./agent rust status          # containers, volumes, images
./agent rust logs            # stdout of the detached container
./agent rust build --no-cache
./agent rust clean           # reclaim host disk space freed inside the container
./agent rust reset-volume    # wipe the home volume (logins, work/, caches)
```

`clean` wraps `container clean`: the container's rootfs and the home volume are
sparse disk images on the host, and deleting files inside the guest (e.g.
`cargo clean`) doesn't shrink them on its own — the freed blocks are never
returned. `clean` punches them out while the container keeps running, so a Mac
Finder/`du` check of the volume's backing file actually drops. Requires
container CLI >= 1.5.0 and a running container (`./agent rust claude` or
`./agent rust remote` first).

Environment knobs:

| Variable       | Default | Purpose                                              |
| -------------- | ------- | ---------------------------------------------------- |
| `AGENT_CPUS`   | `4`     | CPUs for the VM                                      |
| `AGENT_MEMORY` | `8g`    | RAM for the VM (Rust builds want more than the 1g default) |
| `AGENT_MOUNT`  | unset   | Host directory to bind-mount at `/home/agent/work/host` |
| `AGENT_VOLUME_SIZE` | `64g` | Size cap for the home volume. Only applied when the volume is first created; existing volumes are not resized (see "Migrating an existing volume") |
| `AGENT_TRIM_INTERVAL` | `300` | Seconds between in-container `fstrim` runs; `0` disables trim (and the `CAP_SYS_ADMIN` grant) |
| `AGENT_TERM`   | `xterm-256color` | `TERM` passed into the container. Leave default unless you know the image has terminfo for your value — exotic host `TERM`s (Ghostty, Kitty, WezTerm) break `tmux` inside the container with "missing or unsuitable terminal" |

## Disk usage

The container rootfs and home volume are sparse images on the host. Deleting
files in the guest doesn't shrink them unless the guest sends discards, so
build-heavy repos (e.g. anything bundling DuckDB) can balloon the host disk.
Two things bound this:

- **Automatic trim.** The launcher passes `--cap-add CAP_SYS_ADMIN` and
  `entrypoint.sh` runs `fstrim` on `/` and `/home/agent` at boot and every
  `AGENT_TRIM_INTERVAL` seconds, so freed blocks are returned to the host
  without a manual `clean`. If the CLI lacks `--cap-add`, or the capability
  isn't honored, the entrypoint prints a warning and trim is skipped; use
  `./agent rust clean` instead. Note `CAP_SYS_ADMIN` is broad; it applies
  inside the container's VM only.
- **Volume size cap.** New home volumes are created with
  `container volume create -s $AGENT_VOLUME_SIZE` (default 64g).

### Migrating an existing volume

Volumes created before the size cap are uncapped and can't be resized in
place. To move to a capped volume without losing data (stop the agent
container first):

```sh
container volume create -s 64g agent-rust-home-new
container run --rm \
    --volume agent-rust-home:/old --volume agent-rust-home-new:/new \
    --entrypoint cp agent-rust:latest -a /old/. /new/
# Verify the copy, then swap names (there is no volume rename):
container volume delete agent-rust-home
container volume create -s 64g agent-rust-home
container run --rm \
    --volume agent-rust-home-new:/old --volume agent-rust-home:/new \
    --entrypoint cp agent-rust:latest -a /old/. /new/
container volume delete agent-rust-home-new
```


## Layout

```
agent                       launcher script (./agent <container> <command>)
containers/rust/
  Dockerfile                image definition
  entrypoint.sh             root: seeds/chowns the home volume, drops to `agent`
  claude-remote.sh          runs claude --remote-control inside tmux, keeps VM alive
```

Persistent state lives in the named volume `agent-rust-home`, mounted at
`/home/agent`. That covers `~/.claude` and `~/.claude.json` (Claude login,
settings, sessions), `~/.config/gh`, `~/.gitconfig`, `~/.cargo` (crate cache),
and `~/work` (your repos). The image itself is stateless: rebuild it to update
Claude Code, `gh`, or the Rust toolchain.

## Adding another container

Create `containers/<name>/Dockerfile` (copy `rust/` as a starting point and keep
`entrypoint.sh` + `claude-remote.sh`), then `./agent <name> build`. The launcher
derives the image, container and volume names from `<name>`.
