#!/bin/sh
# ComfyUI is opt-in (compose profile "comfy"), so the default stack never starts it.
# Usage: ./comfy.sh [start|stop|status|logs]
set -e
cd "$(dirname "$0")"
case "${1:-start}" in
  start)  podman-compose -f compose.yaml --profile comfy up -d --no-deps comfyui ;;
  stop)   podman rm -f ai-stack_comfyui_1 ;;
  status) podman ps -a --filter name=ai-stack_comfyui_1 --format '{{.Names}}\t{{.Status}}' ;;
  logs)   podman logs -f ai-stack_comfyui_1 ;;
  *)      echo "usage: $0 [start|stop|status|logs]" >&2; exit 1 ;;
esac
