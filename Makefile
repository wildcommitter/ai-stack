# ai-stack: every service is a plain `podman run`, spawned from this Makefile.
# (Replaces podman-compose: no dependency-link quirks, `--replace` recreates
#  a single container atomically.)
#
#   make up                 start the default stack (searxng, llm, MCP servers, webui, init jobs)
#   make down               remove all stack containers (volumes/network are kept)
#   make <svc>              (re)create ONE service in place, e.g. `make webui`
#   make stop-<svc>         remove one service's container
#   make comfy / comfy-down opt-in ComfyUI (shares the GPU with llm)
#   make kali-sandbox       egress-pinned Kali container (services/kali-mcp/scripts/run-sandbox.sh)
#   make ps | logs S=<svc> | build | build-<img> | check
#
#   Open WebUI:  http://localhost:3000   llama-swap: http://localhost:8080/v1
#   ComfyUI:     http://localhost:8188   SearXNG:    http://localhost:8888
#   mcp-search:  http://localhost:8765/mcp   playwright: http://localhost:8931/mcp
#   kali-mcp:    http://localhost:8099/mcp
#   All host ports are bound to 127.0.0.1 only.
#
# Host-specific values (GPU GIDs, model paths) live in .env (see .env.example).

SHELL := /bin/bash
.SHELLFLAGS := -eu -o pipefail -c
# The interactive shell aliases `make` to `make -j28`; startup order matters.
.NOTPARALLEL:
.DEFAULT_GOAL := help

-include .env

# Names kept identical to the old compose project so existing volumes, the
# network and anything that refers to `ai-stack_<svc>_1` keep working.
PROJECT   := ai-stack
NET       := $(PROJECT)_default
ctr        = $(PROJECT)_$(1)_1

# Open WebUI's default model; must be a llama-swap model id.
DEFAULT_MODEL := qwen3.8-27b-heretic

IMG_LLM        := localhost/llamacpp-rocm:gfx1201-v263-38551e8
IMG_COMFYUI    := localhost/comfyui-rocm:gfx1201
IMG_SEARXNG    := docker.io/searxng/searxng:latest
IMG_WEBUI      := ghcr.io/open-webui/open-webui:main
IMG_PYTHON     := docker.io/library/python:3.12-slim
IMG_MCP_SEARCH := localhost/mcp-search:latest
IMG_PLAYWRIGHT := mcr.microsoft.com/playwright/mcp:latest
IMG_KALI_MCP   := localhost/kali-mcp:latest
IMG_KALI       := localhost/kali-sandbox:latest

# user_openwebui holds all chats + tool registrations (never rename/recreate).
# The llm cache holds the ROCm/comgr kernel cache: without it cold loads take minutes.
VOL_WEBUI      := user_openwebui
VOL_LLM_CACHE  := $(PROJECT)_llm_cache
VOL_COMFY_CACHE:= $(PROJECT)_comfyui_cache

# Long-running service: named, on the stack network under its service alias.
RUN     = podman run -d --replace --name $(call ctr,$@) --network $(NET) --network-alias $@ \
          --restart unless-stopped
# One-shot job: same network, no restart.
ONESHOT = podman run -d --replace --name $(call ctr,$@) --network $(NET) --restart no
GPU     = --device /dev/kfd --device /dev/dri \
          --group-add $(RENDER_GID) --group-add $(VIDEO_GID) \
          --security-opt seccomp=unconfined -e HIP_VISIBLE_DEVICES=$(HIP_VISIBLE_DEVICES)

SERVICES := searxng llm mcp-search playwright-mcp kali-mcp webui webui-init webui-mcp-init
ALL_CTRS := $(SERVICES) comfyui

.PHONY: help up down ps logs check prereqs network volumes build build-all \
        $(ALL_CTRS) comfy comfy-down kali-sandbox kali-sandbox-down \
        $(addprefix stop-,$(ALL_CTRS)) \
        build-llm build-comfyui build-mcp-search build-kali-mcp build-kali-sandbox

help:
	@sed -n '1,/^$$/p' $(MAKEFILE_LIST) | sed -n 's/^# \{0,1\}//p'

## ---------- stack ----------

up: prereqs $(SERVICES)
	@echo ">> ai-stack up"; $(MAKE) --no-print-directory ps

# Reverse start order, one at a time, with --depend: removes cleanly even when
# podman holds dependency links between containers (e.g. ones podman-compose made).
down:
	@for s in comfyui $(shell echo $(SERVICES) | tr ' ' '\n' | tac); do \
	  podman rm -f -t 10 --ignore --depend $(PROJECT)_$${s}_1 >/dev/null; done
	@echo ">> ai-stack down (volumes + network kept)"

ps:
	@podman ps -a --filter name='^$(PROJECT)_' --format '{{.Names}}\t{{.Status}}\t{{.Image}}'
	@podman ps -a --filter name='^kali-sandbox$$' --format '{{.Names}}\t{{.Status}}\t{{.Image}}'

logs:
	@test -n "$(S)" || { echo "usage: make logs S=<service>" >&2; exit 1; }
	podman logs -f --tail 200 $(call ctr,$(S))

$(addprefix stop-,$(ALL_CTRS)):
	podman rm -f -t 10 $(call ctr,$(@:stop-%=%))

## ---------- prerequisites ----------

prereqs: check network volumes

check:
	@test -f .env || { echo "!! .env missing: cp .env.example .env and edit it" >&2; exit 1; }
	@$(foreach v,RENDER_GID VIDEO_GID HIP_VISIBLE_DEVICES XDG_RUNTIME_DIR MODELS_DIR COMFYUI_MODELS_DIR COMFYUI_OUTPUT_DIR,\
	  [ -n "$(strip $($(v)))" ] || { echo "!! $(v) not set in .env" >&2; exit 1; };)
	@test -d "$(MODELS_DIR)" || { echo "!! MODELS_DIR=$(MODELS_DIR) does not exist" >&2; exit 1; }
	@test -f config/searxng/settings.yml || { echo "!! config/searxng/settings.yml missing (run scripts/install.sh)" >&2; exit 1; }

network:
	@podman network exists $(NET) || podman network create $(NET)

volumes:
	@podman volume exists $(VOL_WEBUI) || podman volume create $(VOL_WEBUI)
	@podman volume exists $(VOL_LLM_CACHE) || podman volume create $(VOL_LLM_CACHE)
	@podman volume exists $(VOL_COMFY_CACHE) || podman volume create $(VOL_COMFY_CACHE)

# Build a local image only if it is missing (compose's `build:` behaviour).
ensure-image = podman image exists $(1) || $(MAKE) --no-print-directory $(2)

## ---------- services ----------

searxng: network
	$(RUN) -p 127.0.0.1:8888:8080 \
	  -e SEARXNG_BASE_URL=http://searxng:8080/ \
	  -v $(CURDIR)/config/searxng/settings.yml:/etc/searxng/settings.yml:ro \
	  $(IMG_SEARXNG)

llm: network
	$(RUN) -p 127.0.0.1:8080:8080 $(GPU) \
	  -v $(MODELS_DIR):/models:ro \
	  -v $(CURDIR)/config/llama-swap.yaml:/config/llama-swap.yaml:ro \
	  -v $(VOL_LLM_CACHE):/root/.cache \
	  $(IMG_LLM)

mcp-search: network
	@$(call ensure-image,$(IMG_MCP_SEARCH),build-mcp-search)
	$(RUN) -p 127.0.0.1:8765:8000 \
	  -e SEARXNG_URL=http://searxng:8080/search \
	  $(IMG_MCP_SEARCH)

playwright-mcp: network
	$(RUN) -p 127.0.0.1:8931:8931 --init --entrypoint node \
	  $(IMG_PLAYWRIGHT) \
	  /app/cli.js --headless --browser chromium --no-sandbox --isolated \
	  --allowed-hosts '*' --port 8931 --host 0.0.0.0

# Bridge into the separate kali-sandbox container via the host podman socket.
kali-mcp: network
	@$(call ensure-image,$(IMG_KALI_MCP),build-kali-mcp)
	$(RUN) -p 127.0.0.1:8099:8000 \
	  -e MCP_TRANSPORT=streamable-http -e MCP_PORT=8000 \
	  -e SANDBOX_NAME=kali-sandbox -e EXEC_USER=operator \
	  -e CONTAINER_HOST=unix:///run/podman/podman.sock \
	  -v $(XDG_RUNTIME_DIR)/podman/podman.sock:/run/podman/podman.sock \
	  $(IMG_KALI_MCP)

webui: network volumes
	$(RUN) -p 127.0.0.1:3000:8080 \
	  -e OPENAI_API_BASE_URLS=http://llm:8080/v1 \
	  -e OPENAI_API_KEYS=sk-none \
	  -e WEBUI_AUTH=False \
	  -e DEFAULT_MODELS=$(DEFAULT_MODEL) \
	  -e ENABLE_WEB_SEARCH=True \
	  -e WEB_SEARCH_ENGINE=searxng \
	  -e 'SEARXNG_QUERY_URL=http://searxng:8080/search?q=<query>' \
	  -e SEARXNG_LANGUAGE=all \
	  -e WEB_SEARCH_RESULT_COUNT=3 \
	  -e WEB_SEARCH_CONCURRENT_REQUESTS=10 \
	  -e WEB_LOADER_CONCURRENT_REQUESTS=10 \
	  -v $(VOL_WEBUI):/app/backend/data \
	  $(IMG_WEBUI)

# One-shot: installs the ComfyUI tools into Open WebUI (generate_image / describe_image).
webui-init: network
	$(ONESHOT) \
	  -e OPEN_WEBUI_URL=http://webui:8080 \
	  -e 'FUNCTION_SPECS=[{"id": "comfyui_qwen21_t2i", "name": "ComfyUI Qwen-Image-2.1 Text-to-Image", "file": "/functions/comfyui_qwen21_t2i.py"}, {"id": "comfyui_qwen21_vlm", "name": "ComfyUI Image Description (VLM)", "file": "/functions/comfyui_qwen21_vlm.py"}]' \
	  -v $(CURDIR)/services/comfyui/tools:/functions:ro \
	  -v $(CURDIR)/services/comfyui/tools/install_function.py:/install_function.py:ro \
	  $(IMG_PYTHON) python /install_function.py

# One-shot: registers the MCP servers in Open WebUI and attaches them to the default model.
webui-mcp-init: network
	$(ONESHOT) \
	  -e OPEN_WEBUI_URL=http://webui:8080 \
	  -e DEFAULT_MODEL=$(DEFAULT_MODEL) \
	  -v $(CURDIR)/services/webui/provision_mcp.py:/provision_mcp.py:ro \
	  $(IMG_PYTHON) python /provision_mcp.py

# Opt-in (not part of `up`): competes with llm for the 32 GB card.
comfyui: network volumes
	$(RUN) -p 127.0.0.1:8188:8188 $(GPU) \
	  -v $(COMFYUI_MODELS_DIR):/app/models \
	  -v $(COMFYUI_OUTPUT_DIR):/app/output \
	  -v $(VOL_COMFY_CACHE):/root/.cache \
	  $(IMG_COMFYUI) python main.py --listen 0.0.0.0 --port 8188 --cache-none

comfy: comfyui
comfy-down: stop-comfyui

## ---------- kali sandbox (own netns, egress pinned; not on the stack network) ----------

kali-sandbox:
	@$(call ensure-image,$(IMG_KALI),build-kali-sandbox)
	set -a; [ -f $(HOME)/.config/kali-sandbox.env ] && . $(HOME)/.config/kali-sandbox.env; set +a; \
	  cd services/kali-mcp && IMAGE=$(IMG_KALI) ./scripts/run-sandbox.sh

kali-sandbox-down:
	-podman stop -t 10 kali-sandbox
	-podman rm -f kali-sandbox

## ---------- images ----------

build: build-mcp-search build-kali-mcp
build-all: build build-llm build-comfyui build-kali-sandbox

build-llm:
	podman build -t $(IMG_LLM) -f services/llm/Containerfile services/llm
build-comfyui:
	podman build -t $(IMG_COMFYUI) -f services/comfyui/Dockerfile services/comfyui
build-mcp-search:
	podman build -t $(IMG_MCP_SEARCH) services/mcp-search
build-kali-mcp:
	podman build -t $(IMG_KALI_MCP) services/kali-mcp/mcp
build-kali-sandbox:
	IMAGE=$(IMG_KALI) services/kali-mcp/scripts/build.sh
