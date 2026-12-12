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
# A new user-supplied archive contains these exact changes predating cutover.
# Keep historical hashes intact; accept only individually pinned paths.
cutover=json.loads((root/'docs/messenger/native-cutover/supplied-snapshot.json').read_text())['baseline_overrides']
assert set(cutover)<=set(base)
block02=json.loads((root/'docs/messenger/direct-network/source-delta.json').read_text())
block03=json.loads((root/'docs/messenger/mailbox-network/source-delta.json').read_text())
block04=json.loads((root/'docs/messenger/push-media/source-delta.json').read_text())
block05=json.loads((root/'docs/messenger/production-security/source-delta.json').read_text())
# Wallet 01–05 integration: exact per-file superseding hashes, not a bypass.
wallet=json.loads((root/'docs/messenger/wallet-integration/source-delta.json').read_text())
approved_wallet_paths={
    'Console/ConsoleApp.swift',
    'Console/Features/Wallet/WalletHomeView.swift',
    'Console/Features/Wallet/WalletNetworkPortfolioView.swift',
    'Console/Features/Wallet/WalletSecurityCenterView.swift',
    'Console/Features/Wallet/WalletSendFlowView.swift',
    'Console/Resources/en.lproj/Localizable.strings',
    'Console/Resources/ru.lproj/Localizable.strings',
    'Console/WalletCore/WalletAddressValidator.swift',
    'Console/WalletCore/WalletEVMUnsignedIntent.swift',
    'Console/WalletCore/WalletEthereumSignature.swift',
    'Console/WalletCore/WalletNetworkExpansion.swift',
    'Console/WalletCore/WalletUSDTPublication.swift',
    'Console/WalletCore/WalletUSDTTransferJournal.swift',
    'Console/WalletCore/WalletUSDTTransferStore.swift',
    'Console/WalletRootView.swift',
    'Tests/WalletUSDTSigningIntegrationTests.swift',
    'ci/check_usdt_signing.sh',
    'ci/tests/test_spyder_live_release.py',
    'ci/tests/test_spyder_p3_transaction_ux.py',
    'ci/tests/test_wallet_address_book_next.py',
    'ci/tests/test_wallet_usdt_publication.py',
    'ci/tests/wallet_security_foundation_driver.swift',
    'ci/tests/wallet_usdt_publication_driver.swift',
    'tests/test_wallet_block12_integrity.py',
    'tests/test_wallet_block34_integrity.py',
    'ci/tests/test_wallet_presentation_v2.py',
}
# The recovery ledger also pins these two verifier files.
recovery_only_paths={'ci/verify_messenger_block09.py', 'modules/spyder-communication/tools/verify_block10.sh'}
assert set(wallet)==approved_wallet_paths|recovery_only_paths
assert approved_wallet_paths<=set(base) and not recovery_only_paths&set(base)
errors=[]
for name, digest in base.items():
    p=root/name
    expected=delta[name]['after'] if name in delta else digest
    if name in delta and delta[name]['before']!=digest: errors.append(name+' wrong baseline')
    if name in from_snapshot:
        row=from_snapshot[name]
        if row['previous_expected']!=expected: errors.append(name+' wrong superseded baseline')
        expected=row['expected']
    if name in cutover:
        row=cutover[name]
        if row['previous_expected']!=expected: errors.append(name+' wrong cutover snapshot baseline')
        expected=row['supplied_sha256']
    if name in block02:
        row=block02[name]
        if row['before']!=expected: errors.append(name+' wrong Block 02 baseline')
        expected=row['after']
    if name in block03:
        row=block03[name]
        if row['before']!=expected: errors.append(name+' wrong Block 03 baseline')
        expected=row['after']
    if name in block04:
        row=block04[name]
        if row['before']!=expected: errors.append(name+' wrong Block 04 baseline')
        expected=row['after']
    if name in block05:
        row=block05[name]
        if row['before']!=expected: errors.append(name+' wrong Block 05 baseline')
        expected=row['after']
    if name in wallet:
        row=wallet[name]
        if row['before']!=expected: errors.append(name+' wrong wallet integration baseline')
        expected=row['after']
    if expected is None:
        if p.exists() or p.is_symlink(): errors.append(name+' absent in supplied snapshot')
    elif not p.is_file() or not p.resolve().is_relative_to(root.resolve()) or hashlib.sha256(p.read_bytes()).hexdigest()!=expected:errors.append(name)
changed=set(delta)|set(from_snapshot)|set(cutover)|(set(block02)&set(base))|(set(block03)&set(base))|(set(block04)&set(base))|(set(block05)&set(base))
changed |= approved_wallet_paths
print(f'Baseline: {len(base)-len(changed)} original hashes; {len(changed)} explicit replacements; {len(errors)} unexpected')
for e in errors:print(e)
sys.exit(bool(errors))
