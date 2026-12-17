#!/bin/zsh
set -euo pipefail
sudo rm -rf /Library/Audio/Plug-Ins/HAL/AudioEQMic.driver
sudo killall -9 coreaudiod
echo "AudioEQ Mic désinstallé."
