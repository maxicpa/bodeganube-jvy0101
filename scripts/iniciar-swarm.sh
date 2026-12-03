#!/usr/bin/env bash
set -euo pipefail
if [[ $# != 1 ]]; then
  echo "Uso: bash scripts/iniciar-swarm.sh IP_PRIVADA_MANAGER" >&2
  exit 2
fi
if [[ $(docker info --format '{{.Swarm.LocalNodeState}}') != active ]]; then
  docker swarm init --advertise-addr "$1"
fi
docker node update --label-add bodeganube_db=true "$(docker info --format '{{.Swarm.NodeID}}')"
docker node ls
