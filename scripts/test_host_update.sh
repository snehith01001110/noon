#!/bin/bash
# Private Core/OpenSSH fixture; previous published helper -> current, no app launch.
set -euo pipefail
: "${ATLAS_PREVIOUS_REMOTE_DIR:?Set the previous published bundle's remote resources}"
: "${ATLAS_NEWER_REMOTE_DIR:?Set a synthetic newer helper fixture (not a release)}"
export ATLAS_HOST_HARNESS_SOURCE=scripts/test_host_update.swift
export ATLAS_HOST_HARNESS_WRAPPER=scripts/test_host_update.py
exec bash "$(dirname "$0")/test_host_connection.sh" "$@"
