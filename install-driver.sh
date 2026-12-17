#!/bin/zsh
# Installs the AudioEQ Mic virtual device (asks for your admin password).
set -euo pipefail
cd "$(dirname "$0")"
[[ -d build/AudioEQMic.driver ]] || ./build.sh
sudo rm -rf /Library/Audio/Plug-Ins/HAL/AudioEQMic.driver
sudo cp -R build/AudioEQMic.driver /Library/Audio/Plug-Ins/HAL/
sudo chown -R root:wheel /Library/Audio/Plug-Ins/HAL/AudioEQMic.driver
sudo killall -9 coreaudiod
echo "AudioEQ Mic installé. Le son se coupe une seconde, le temps que Core Audio redémarre."
