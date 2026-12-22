#!/usr/bin/env bash
# Python test programs remain independent; the CI plan does not execute them.
exec swift "$(dirname "$0")/test_platform.swift" "$@"
