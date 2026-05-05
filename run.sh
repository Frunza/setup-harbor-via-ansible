#!/bin/sh

# Exit immediately if a simple command exits with a nonzero exit value
set -e

docker build --build-arg SSH_PRIVATE_KEY="$SSH_PRIVATE_KEY" -t ansibleharborinstall .
docker compose -f dockerCompose.yml run --rm main
