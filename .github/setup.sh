#!/bin/sh
# Installs what the tests need, on Linux and macOS: the newest preview of the Rex
# server, and a release of Neovim.   sh .github/setup.sh v0.13.0 FOLDER
set -eu
version=$1 folder=$2

case $(uname -s) in Darwin) system=macos rex=darwin ;; *) system=linux rex=linux ;; esac
case $(uname -m) in arm64 | aarch64) cpu=arm64 rex=$rex-arm64 ;; *) cpu=x86_64 rex=$rex-amd64 ;; esac
mkdir -p "$folder"
cd "$folder"

curl -fsSL --retry 3 https://blob.superlogical.com/api/releases/rex/preview -o rex.json
jq -r --arg name "rex-$rex.zip" '.artifacts[] | select(.filename == $name) | "\(.downloadUrl) \(.sha256)"' rex.json > rex.txt
read -r url sum < rex.txt
curl -fsSL --retry 3 "$url" -o rex.zip
echo "$sum  rex.zip" | shasum -a 256 -c -
unzip -qo rex.zip rex

curl -fsSL --retry 3 "https://github.com/neovim/neovim/releases/download/$version/nvim-$system-$cpu.tar.gz" | tar xz
ln -sf "nvim-$system-$cpu/bin/nvim" nvim

./rex version
./nvim --version
