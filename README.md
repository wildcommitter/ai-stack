<div align="center">

# 🧩 ai-stack — a complete local AI stack on AMD (no NVIDIA, no CUDA, no cloud)

### Run your own LLM chat, web search, image generation, browser automation, and a sandboxed security lab — 100% self-hosted on an **AMD Radeon** GPU with **ROCm**.

![Podman](https://img.shields.io/badge/Podman-rootless-892CA0)
![ROCm](https://img.shields.io/badge/ROCm-gfx1201%20(RDNA4)-ED1C24)
![AMD R9700](https://img.shields.io/badge/GPU-Radeon%20AI%20PRO%20R9700%2032GB-000000)
![No CUDA](https://img.shields.io/badge/CUDA-not%20required-76B900)
![Open WebUI](https://img.shields.io/badge/Open%20WebUI-chat%20%2B%20tools-0A0A0A)
![MCP](https://img.shields.io/badge/MCP-3%20tool%20servers-2EA043)
![License](https://img.shields.io/badge/license-MIT-blue)

</div>

> **Run LLMs locally on AMD.** A private, offline-capable AI platform — a self-hosted
> ChatGPT-style assistant, local Stable-Diffusion-style image generation, and
> AI tool-use — built entirely on **AMD ROCm**. No NVIDIA card, no CUDA, no API
> keys, no subscription. One GPU, one `git clone`, one script.

<div align="center">
<img src="docs/demo.gif" alt="Local AI on AMD ROCm: Open WebUI, llama.cpp, ComfyUI and MCP tools running self-hosted on a Radeon GPU" width="900">
</div>

## Why AMD? (the short version)

Running large models usually means paying the NVIDIA premium. You don't have to.
Modern **AMD Radeon** cards ship with a lot of VRAM per dollar, and the open
**ROCm** stack now runs llama.cpp, ComfyUI and the whole local-AI toolchain well —
*if* someone has already worked out the images, flags and VRAM juggling. This repo
is that work, done and reproducible:

- ✅ **No CUDA, no vendor lock-in** — every service runs on ROCm.
- ✅ **More VRAM for your money** — a 32 GB card runs a 27–30B chat model (with
  vision) *and* image generation (see [VRAM handoff](#the-interesting-part-vram-handoff)).
- ✅ **Private & offline** — nothing leaves your machine; all ports bind to `127.0.0.1`.
- ✅ **Turnkey** — clone, run `install.sh`, pull models, `systemctl start`.

## What you get

| Capability | How |
|---|---|
| 💬 **Local LLM chat** (private ChatGPT alternative) | Open WebUI + llama.cpp/llama-swap, OpenAI-compatible API |
| 👁️ **Vision / image understanding** | a 30B multimodal model in llama.cpp — drop in a screenshot, invoice or diagram and ask |
| 🔎 **Web search in chat** | SearXNG + an MCP search tool |
| 🎨 **Image generation** | ComfyUI (Qwen-Image) on ROCm, called from chat |
| 🌐 **Browser automation** | Playwright MCP (headless Chromium) |
| 🛡️ **Sandboxed security lab** | Kali toolbox over MCP, network-egress-pinned |
| ♻️ **Supervised & reproducible** | rootless Podman + systemd, one `Makefile` of plain `podman run`s |

## Hardware

Built and tuned on the **AMD Radeon AI PRO R9700** (32 GB, RDNA4, `gfx1201`) with
**ROCm**. It should port to other ROCm-supported Radeon cards by adjusting the
image targets and `.env` — the architecture is GPU-agnostic; only the two local
image tags (`llamacpp-rocm`, `comfyui-rocm`) are built for `gfx1201`.

## Architecture

```
                 ┌───────────────── Open WebUI (chat UI) ─────────────────┐
  you  ──────►   │  models: Qwen3.8-27B · Muse Glimmer 1.5 30B (vision)   │
                 └───┬───────────────┬───────────────┬───────────────┬────┘
                     │ /v1 (chat)    │ MCP           │ MCP           │ MCP
                     ▼               ▼               ▼               ▼
                  llm            mcp-search     playwright-mcp     kali-mcp
               (llama-swap)         │                               │ podman.sock
               GGUF on demand       ▼                               ▼  (exec)
               ROCm / gfx1201     searxng                      kali-sandbox
                                                            (egress-pinned lab)

  comfyui (image gen, ROCm) is invoked by Open WebUI tools; llama-swap frees
  VRAM first so the diffusion pipeline fits. Everything binds to 127.0.0.1.
```

## Models

`llama-swap` serves these on demand and unloads them on an idle timeout, so the
card only ever holds one of the big two. All of them are in
[`config/llama-swap.yaml`](config/llama-swap.yaml) and in `download-model.sh`'s
catalog (`download-model.sh list`).

| Model | What it's for | VRAM @ 131K ctx | Decode speed (measured) |
|---|---|---|---|
| **Qwen3.8-27B Heretic** (Q6_K) | general chat + coding, embedded MTP drafter | ~29 GB | 30–38 tok/s prose |
| **Muse Glimmer 1.5 30B Heretic** (Q6_K) | chat, coding, **vision**, DFlash-2 drafter, 1M-token-capable arch | ~32 GB | 40 tok/s prose, 83 tok/s code |
| **Qwen2.5-Coder 1.5B** (Q8_0) | FIM / inline completion | ~2 GB | very fast |

Measured on an R9700 with `q8_0` KV cache and speculative decoding on — see the
[benchmarks page](https://wildcommitter.github.io/ai-stack/r9700-llm-benchmarks.html).
Glimmer is deliberately **outside** the `coding` group: with the vision projector
and the drafter resident it uses ~32 of 34.2 GB, so it cannot sit next to the 27B
and llama-swap swaps the two. It also needs the patched chat template shipped
next to its weights (`--chat-template-file`); see
[`AGENTS.md`](AGENTS.md#component-specific-gotchas) and
`services/llm/glimmer-chat-template.sh`.

llama.cpp is **pinned by commit** in `services/llm/Containerfile` (currently
`38551e8`, the first upstream commit with Glimmer 1.5 vision), so `make build-llm`
is reproducible.

## Quick start

**Prerequisites:** an AMD ROCm GPU (tuned for the R9700 / `gfx1201`), rootless
Podman + GNU make, and the local images built (`make build-all`: `llamacpp-rocm`,
`comfyui-rocm`, `mcp-search`, `kali-mcp`, the Kali sandbox).

```bash
git clone https://github.com/wildcommitter/ai-stack.git && cd ai-stack
./scripts/install.sh                 # writes .env + secrets, installs systemd units, makes the volume
$EDITOR .env                         # GPU GIDs, model paths
./download-model.sh all <HF_TOKEN>   # fetch models (sha256-verified) into your model dirs
systemctl --user start ai-stack.service
```

Open **http://localhost:3000** and chat. `download-model.sh list` shows the model
catalog; downloads are resumable and checksum-verified.

## The interesting part: VRAM handoff

A 32 GB card holds one big LLM (~29 GB for the 27B with its KV cache, ~32 GB for
the 30B with vision and a drafter) *or* an image pipeline — not both, and not two
big LLMs at once. ai-stack treats VRAM as shared: `llama-swap` loads models on demand
and unloads it after an idle timeout, and the image tool unloads the LLM before a
ComfyUI job and frees it afterward. One GPU, many workloads, no out-of-memory, no
manual juggling. Details in [`config/llama-swap.yaml`](config/llama-swap.yaml).

## FAQ

**Can I run a local LLM on an AMD GPU without NVIDIA/CUDA?**
Yes — that's the whole point. Every component here runs on AMD ROCm.

**Is this a self-hosted, private ChatGPT alternative?**
Yes. Open WebUI gives you a familiar chat interface over a local model; nothing
leaves your machine and there are no API keys or usage fees.

**Does it do local image generation (like Stable Diffusion) too?**
Yes, via ComfyUI on ROCm, callable directly from the chat.

**Can the local model *read* images?**
Yes. Muse Glimmer 1.5 30B runs with its vision projector in llama.cpp, so you can
paste a screenshot, photo or scanned invoice into Open WebUI (or send it through
the OpenAI-compatible API) and ask about it — all on the same AMD card, offline.

**What AMD GPU do I need?**
Developed on the Radeon AI PRO R9700 (32 GB, RDNA4). Other ROCm cards should work
with image-target and `.env` tweaks; more VRAM lets you run larger models.

**How do I keep the LLM and image model from running out of VRAM?**
They don't coexist — llama-swap and the image tool hand VRAM back and forth
automatically. See [VRAM handoff](#the-interesting-part-vram-handoff).

**Can an AI agent use tools here?**
Yes — web search, a headless browser, and a sandboxed shell are exposed as MCP
servers, usable from Open WebUI or any MCP-aware client.

## Repository layout

```
ai-stack/
├── Makefile              # the whole stack as podman runs (`make help`; paths via .env)
├── download-model.sh     # checksum-verified Hugging Face model fetcher
├── config/               # llama-swap + searxng config
├── services/             # llm, comfyui, mcp-search, kali-mcp (each buildable)
├── systemd/              # supervised boot units
├── scripts/install.sh    # one-shot host setup
└── AGENTS.md             # technical source of truth / contributor guide
```

## Security & responsible use

The Kali component is for **learning and authorized testing only** — standard,
openly-available tooling inside a network-isolated container. Use it only on
systems you own or have explicit permission to test. Secrets are generated
locally and never committed; model weights live outside the repo.

## License

[MIT](LICENSE).

---

<div align="center">
<sub>Local-first AI on AMD ROCm — self-hosted LLM chat, image generation and agent tools, no CUDA required.</sub>
</div>
