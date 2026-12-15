#!/usr/bin/env bash

packages=$(<data/npm.txt)

# puppeteer (used by mintlify) needs this directory to exist
$dry mkdir -p ~/.cache/puppeteer

for package in $packages
do
    if [[ -z "$dry" ]] && npm list -g "$package" &>/dev/null; then
        echo "$package already installed, skipping"
    else
        $dry npm install -g --force "$package"
    fi
done
