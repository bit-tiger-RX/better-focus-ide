# SPDX-License-Identifier: GPL-3.0-or-later
$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot
if (-not (Get-Command cargo -ErrorAction SilentlyContinue)) {
  throw "需要先安装 Rust：https://rustup.rs"
}
if (-not (Get-Command npm -ErrorAction SilentlyContinue)) {
  throw "需要 Node.js，用于 Tauri CLI"
}
npm install
npx tauri build --target x86_64-pc-windows-msvc
Write-Host "产物在 src-tauri\target\x86_64-pc-windows-msvc\release\bundle\nsis\"
