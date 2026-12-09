#!/usr/bin/env python3
"""Validate baseline + explicit integration delta. Run after applying the overlay."""
import hashlib,json,sys
from pathlib import Path
root=Path(__file__).resolve().parents[1]
base=json.loads((root/'docs/messenger/block01/baseline.json').read_text())['sha256']
delta=json.loads((root/'docs/messenger/block09/original-delta.json').read_text())
allowed={'Console/ChatLive/SpyderChatService.swift','Console/ConsoleApp.swift','Console/Features/Chats/ChatDetailView.swift','Console/Features/Chats/ChatsHomeView.swift','Console/Features/Chats/SpyderConversationModels.swift','Console/Features/Chats/SpyderInvitePage.swift','Packages/SpyderCore/Sources/SpyderCore/LocalIdentityStore.swift'}
assert set(delta)==allowed
# Preserve the original audit ledger. Only these exact, documented paths from
# the latest user-supplied snapshot and unified-account patch may supersede it.
from_snapshot=json.loads((root/'docs/unified-account/baseline-overrides.json').read_text())
approved_snapshot_paths=['Console/ChatLive/SpyderChatService.swift', 'Console/ConsoleApp.swift', 'Console/Features/Chats/ChatDetailView.swift', 'Console/Features/Chats/SpyderMessengerHistoryView.swift', 'Console/Features/Onboarding/WalletOnboardingView.swift', 'Console/Features/SpyderID/SpyderIDStore.swift', 'Console/Features/SpyderID/SpyderIDVisualPreview.swift', 'Console/Features/SpyderID/SpyderPassIntelligencePolicy.swift', 'Console/Features/SpyderID/SpyderPassLanguage.swift', 'Console/Features/SpyderID/SpyderPassMediaIntelligence.swift', 'Console/Features/SpyderID/SpyderPassQuickActions.swift', 'Console/Features/SpyderID/SpyderPassSearch.swift', 'Console/Features/SpyderID/SpyderPassTemporaryMedia.swift', 'Console/Features/SpyderID/SpyderPassTransferView.swift', 'Console/Features/SpyderID/SpyderPersonalBinding.swift', 'Console/Features/SpyderID/SpyderPersonalEnrollmentView.swift', 'Console/Features/SpyderID/SpyderSeedBackupView.swift', 'Console/Features/SpyderID/SpyderUnifiedIdentityView.swift', 'Console/Features/SpyderID/SpyderVaultChatView.swift', 'Console/Resources/en.lproj/Localizable.strings', 'Console/Resources/ru.lproj/Localizable.strings', 'Console/Security/WalletAppLockPreference.swift', 'Console/Security/WalletSessionPolicy.swift', 'Console/Security/WalletVault.swift', 'Console/WalletRootView.swift', 'Packages/NativeComposerKit/Sources/NativeComposerKit/Composer.swift', 'Packages/NativeComposerKit/Sources/NativeComposerKit/Configuration.swift', 'Packages/SpyderCore/Sources/SpyderCore/LocalIdentityStore.swift', 'ci/tests/test_spyder_chat_autoconnect.py', 'ci/tests/test_spyder_chat_compact_navigation.py', 'ci/tests/test_spyder_chat_experience.py', 'ci/tests/test_spyder_messenger_block02.py', 'ci/tests/test_spyder_native_components_integration.py', 'ci/tests/test_spyder_native_experience_block01.py', 'ci/tests/test_spyder_pass_block01.py', 'ci/tests/test_spyder_uiux301.py', 'ci/tests/test_spyder_vault_touch_hotfix.py', 'ci/tests/test_spyder_vault_v2.py', 'ci/tests/test_wallet_authentication_cleanup.py', 'ci/tests/test_wallet_installation_session.py', 'ci/tests/wallet_installation_session_driver.swift']
assert set(from_snapshot)==set(approved_snapshot_paths) and set(from_snapshot)<=set(base)
errors=[]
for name, digest in base.items():
    p=root/name
    expected=delta[name]['after'] if name in delta else digest
    if name in delta and delta[name]['before']!=digest: errors.append(name+' wrong baseline')
    if name in from_snapshot:
        row=from_snapshot[name]
        if row['previous_expected']!=expected: errors.append(name+' wrong superseded baseline')
        expected=row['expected']
    if not p.is_file() or not p.resolve().is_relative_to(root.resolve()) or hashlib.sha256(p.read_bytes()).hexdigest()!=expected:errors.append(name)
changed=set(delta)|set(from_snapshot)
print(f'Baseline: {len(base)-len(changed)} original hashes; {len(changed)} explicit replacements; {len(errors)} unexpected')
for e in errors:print(e)
sys.exit(bool(errors))
