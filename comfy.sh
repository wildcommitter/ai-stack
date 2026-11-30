#!/bin/sh
# ComfyUI is opt-in (not part of `make up`), so the default stack never starts it.
# Thin wrapper over the Makefile. Usage: ./comfy.sh [start|stop|status|logs]
set -e
cd "$(dirname "$0")"
case "${1:-start}" in
  start)  exec make --no-print-directory comfy ;;
  stop)   exec make --no-print-directory comfy-down ;;
  status) podman ps -a --filter name=ai-stack_comfyui_1 --format '{{.Names}}\t{{.Status}}' ;;
  logs)   exec make --no-print-directory logs S=comfyui ;;
  *)      echo "usage: $0 [start|stop|status|logs]" >&2; exit 1 ;;
esac
