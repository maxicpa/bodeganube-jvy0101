#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
: "${IMAGE_REPO:?Define el prefijo de imágenes}"
: "${IMAGE_TAG:?Define el tag de imágenes}"
docker stack deploy --compose-file docker-stack.yml bodeganube
docker stack services bodeganube
