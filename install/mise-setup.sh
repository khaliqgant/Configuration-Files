#!/usr/bin/env bash
set -e
echo "Installing languages from mise.toml"
$dry mise trust "$HOME/Configuration-Files/mise.toml"
$dry mise install
