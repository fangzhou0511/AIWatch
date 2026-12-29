#!/bin/zsh
cd "${0:A:h}"
echo "进入 Codex 后，请输入 /hooks，检查并信任指向 AIWatchSignal 的 4 项配置。完成后输入 /exit。"
exec /Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex
