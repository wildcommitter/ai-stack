# AGENTS.md

Guidance for AI agents (and humans) working in this repo. Read this before
editing — the stack is **live** on this host and several things bite if you
touch them naively.

## What this repo is

A rootless-Podman AI stack (Open WebUI + llama-swap + ComfyUI + SearXNG + three
MCP servers) plus a network-sandboxed Kali toolbox. It is the **live source**:
systemd user units run the stack straight from this directory. Changes here are
not hypothetical — they affect the running host on the next restart.

See [`README.md`](README.md) for the service map and deploy steps.

## Golden rules

1. **Never commit secrets.** `.env` and `config/searxng/settings.yml` are real
   and gitignored; only their `*.example` siblings are tracked. Before any
   commit, verify: `git grep -nE 'secret_key|hf_[A-Za-z0-9]{20,}|AKIA' $(git diff --cached --name-only)` → must be empty.
2. **Models never go in git.** Tens of GB live at the `.env` paths
   (`MODELS_DIR`, `COMFYUI_MODELS_DIR`). `.gitignore` blocks `*.gguf`/`*.safetensors`.
3. **The Open WebUI volume is external** (`user_openwebui`). Do not rename it,
   change `VOL_WEBUI` in the `Makefile`, or recreate the volume, or you orphan
   all chat data + tool registrations.
4. **Confirm before destructive/outward actions** (removing containers, pushing
   to a remote, deleting volumes). The stack is someone's running system.

## Running & restarting

The stack is a `Makefile` of plain `podman run`s (no podman-compose). `make help`
lists the targets. Note the interactive shell aliases `make` to `make -j28`; the
Makefile sets `.NOTPARALLEL`, so ordering still holds.

```bash
systemctl --user status  ai-stack.service kali-sandbox.service
make ps                                          # stack + kali-sandbox containers
make logs S=<svc>                                # tail one service
make <svc>                                       # recreate ONE service in place (podman run --replace)
make up / make down                              # whole stack (down keeps volumes + network)
make check                                       # validate .env + required files
make -n up                                       # dry-run: print every podman run
systemctl --user restart kali-sandbox.service    # recycle just the Kali sandbox
```

- `ai-stack.service` runs `make up` / `make down`; it is ordered `After=` and
  `Wants=` `kali-sandbox.service` (which runs `make kali-sandbox`). Containers
  are named `ai-stack_<svc>_1` on network `ai-stack_default` with the service
  name as DNS alias (same names the old compose project used).
- **Deploy a change to ONE service with `make <svc>`**, not a unit restart. Each
  service target is `podman run -d --replace`, which swaps that one container and
  touches nothing else. Restart the whole unit only for stack-wide changes.
- Editing a build context (`services/mcp-search`, `services/kali-mcp/mcp`):
  `make build-<svc> && make <svc>`, then confirm the new image with
  `podman inspect ai-stack_<svc>_1 --format '{{.Image}}'`. Service targets only
  auto-build a local image when it is missing.
- Changing a service's flags/env/ports = edit its target in `Makefile`, then
  `make <svc>`.
- If a recreate wedges on `name "ai-stack_<svc>_1" is already in use by <hash>`
  / `directory not empty` on the overlay `merged`, the container is stuck in
  storage: `podman unshare rm -rf <storage>/overlay/<HASH>/merged` then
  `podman rm --force --storage <hash>`, and retry `make <svc>`.

## Component-specific gotchas

- **llama-swap** has **no default-model / fallback key** — it routes by the
  request's `model` name (`/v1/models` is alphabetical). The stack's default
  model is Open WebUI's `DEFAULT_MODELS` (`DEFAULT_MODEL` in the `Makefile`) / the
  `ui.default_models` config row. Don't invent a llama-swap default.
- **GPU handoff:** the 27B LLM (~28 GB) and ComfyUI can't share the 32 GB card.
  llama-swap unloads on idle TTL; don't add `persist: true` to the 27B.
- **ROCm kernel cache (cold-load speed):** on the gfx1201 arch, llama.cpp/ROCm
  JIT-compiles kernels on first inference and caches them in `/root/.cache`
  (comgr `llvmcache-*`). This is a **one-time ~3–5 min** cost. The `llm` and
  `comfyui` services mount persistent volumes (`llm_cache`, `comfyui_cache`) at
  `/root/.cache` so that cost survives container recreation — **do not remove
  them**, or the first inference after every recreate/rebuild/reboot stalls
  for minutes while it recompiles. With the cache warm, a 27B cold load is ~3 s.
  A truly fresh cache (new GPU/driver) pays the warmup once, then it's permanent.
- **kali-mcp is a bridge**, not a toolbox: it execs into the separate
  `kali-sandbox` container via the mounted podman socket. `kali-sandbox` is
  **not** on the stack network: it has its own egress-pinned netns, started by `kali-sandbox.service` (`make kali-sandbox`). If tools report
  "container not running", start that unit.
- **kali egress** is pinned to an interface/VPN by `services/kali-mcp/scripts/run-sandbox.sh`
  (configure via `~/.config/kali-sandbox.env`, `TUNNEL_IFACE=...`).
- **Open WebUI config** lives in the `user_openwebui` volume's sqlite
  (`/app/backend/data/webui.db`, key-value `config` table). It is read into an
  in-memory snapshot at startup, so DB edits need a `webui` restart to take
  effect, and anonymous `/api/config` omits auth-gated fields (use the app's
  `Config.get` to verify, not an unauthenticated curl).

## Models (`download-model.sh`)

`./download-model.sh list` shows the catalog; download by id or number with an
optional HF token (2nd arg / `-t` / `HF_TOKEN`). Downloads are
**sha256-verified** against HF's published checksum.

- A present file whose checksum matches is skipped.
- A size/checksum **mismatch is re-downloaded fresh** — never resumed — so two
  different files are never spliced. Pass `--resume` only for a genuine
  interrupted partial of the *same* file.

## Conventions

- Shell: target `bash` (scripts use `#!/usr/bin/env bash`). Note the interactive
  shell on this host is **zsh**, where unquoted `$var` does not word-split — use
  arrays, quoting, or `xargs` when iterating command output.
- Keep host-specific values in `.env`; keep paths in the `Makefile`
  `$(CURDIR)`-relative or `.env`-variable-driven. Absolute `/home/...` paths belong only in `.env`.
- Commit in focused pieces with a clear subject line. End commit messages with:
  `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`

## Before you commit

1. `make check` passes and `make -n up` expands as expected.
2. Secret scan on staged files is empty (rule 1 above).
3. Only intended files staged (`git status`); no `.venv/`, `work/`, models, or
   `*.log`.
