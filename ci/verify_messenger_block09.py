#!/usr/bin/env python3
"""Validate baseline + explicit integration delta. Run after applying the overlay."""
import hashlib,json,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
base=json.loads((root/'docs/messenger/block01/baseline.json').read_text())['sha256']
delta=json.loads((root/'docs/messenger/block09/original-delta.json').read_text())
allowed={'Console/ChatLive/SpyderChatService.swift','Console/ConsoleApp.swift','Console/Features/Chats/ChatDetailView.swift','Console/Features/Chats/ChatsHomeView.swift','Console/Features/Chats/SpyderConversationModels.swift','Console/Features/Chats/SpyderInvitePage.swift','Packages/SpyderCore/Sources/SpyderCore/LocalIdentityStore.swift'}
assert set(delta)==allowed
errors=[]
for name, digest in base.items():
    p=root/name
    expected=delta[name]['after'] if name in delta else digest
    if name in delta and delta[name]['before']!=digest: errors.append(name+' wrong baseline')
    if not p.is_file() or not p.resolve().is_relative_to(root.resolve()) or hashlib.sha256(p.read_bytes()).hexdigest()!=expected:errors.append(name)
print(f'Block 09 baseline: {len(base)-len(delta)} preserved; {len(delta)} approved replacements; {len(errors)} unexpected')
for e in errors:print(e)
sys.exit(bool(errors))
