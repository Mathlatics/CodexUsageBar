#!/usr/bin/env python3
"""Register the local Chromium messaging bridge after extension installation is approved."""
from pathlib import Path
import datetime
import json
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
app = Path.home() / 'Applications/CodexUsageBar.app'
bridge = app / 'Contents/MacOS/CodexCreditsBridge'
if not bridge.is_file():
    raise SystemExit('请先安装包含 CodexCreditsBridge 的 Codex 用量 App。')
subprocess.run(['codesign', '--verify', '--deep', '--strict', str(app)], check=True)
identity = (root / 'Support/credits-extension-id.txt').read_text().strip()
manifest = {
    'name': 'com.leocyan.codexusagebar.credits',
    'description': 'Local OpenAI credit records for Codex Usage Bar',
    'path': str(bridge), 'type': 'stdio',
    'allowed_origins': [f'chrome-extension://{identity}/'],
}
folder = Path.home() / 'Library/Application Support/Chromium/NativeMessagingHosts'
folder.mkdir(parents=True, exist_ok=True)
path = folder / (manifest['name'] + '.json')
if path.exists():
    backup = Path.home() / 'Library/Caches/CodexUsageBar-backups' / datetime.datetime.now().strftime('%Y%m%d-%H%M%S-bridge-registration')
    backup.mkdir(parents=True, exist_ok=True)
    shutil.copy2(path, backup / path.name)
path.write_text(json.dumps(manifest, indent=2) + '\n')
path.chmod(0o600)
print(f'已登记本机连接：{path}')
print(f'仅允许扩展：{identity}')
