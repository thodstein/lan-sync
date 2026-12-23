/// Экран «Пароли и контакты»: Vault (AES-256-GCM), CSV/.lsyncvault и контакты.
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io' show Platform;
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart' show Clipboard, ClipboardData;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:qr_flutter/qr_flutter.dart';

import '../l10n_ui.dart';

import '../../core/crypto/crypto_service.dart';
import '../../core/database/app_database.dart';
import '../../core/models/contact_models.dart';
import '../../vault/contacts/contacts_sync_service.dart';
import '../../vault/passwords/generator_profiles.dart';
import '../../vault/passwords/passphrase_generator.dart';
import '../../vault/passwords/password_generator.dart';
import '../../vault/passwords/password_vault_service.dart';
import '../../vault/passwords/totp.dart';
import '../providers.dart';
import '../ui_formatters.dart';
import '../widgets/reauth_dialog.dart';
import 'password_widgets.dart';

import 'vault_extras_tabs.dart';

part 'vault_contacts_tab.dart';
part 'vault_edit_dialogs.dart';
part 'vault_passwords_tab.dart';
part 'vault_pro_dialogs.dart';
part 'vault_totp_tab.dart';

class PasswordsContactsScreen extends ConsumerStatefulWidget {
  const PasswordsContactsScreen({super.key});

  @override
  ConsumerState<PasswordsContactsScreen> createState() =>
      _PasswordsContactsScreenState();
}

class _PasswordsContactsScreenState
    extends ConsumerState<PasswordsContactsScreen> {
  AppServices? _services;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      _services = ref.read(appServicesProvider);
      // Раздел «Пароли» защищён FLAG_SECURE, пока открыт на экране.
      _services!.auth.addSecureReason('vault');
    });
  }

  @override
  void dispose() {
    _services?.auth.removeSecureReason('vault');
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 5,
      child: Column(
        children: <Widget>[
          Material(
            color: Theme.of(context).colorScheme.surface,
            child: TabBar(
              isScrollable: true,
              tabs: <Widget>[
                Tab(
                  icon: const Icon(Icons.key_rounded),
                  text: context.tr('Пароли (Vault)'),
                ),
                Tab(
                  icon: const Icon(Icons.vpn_key_rounded),
                  text: context.tr('Passkeys'),
                ),
                Tab(
                  icon: const Icon(Icons.sticky_note_2_outlined),
                  text: context.tr('Заметки'),
                ),
                Tab(
                  icon: const Icon(Icons.password_rounded),
                  text: context.tr('TOTP'),
                ),
                Tab(
                  icon: const Icon(Icons.contacts_rounded),
                  text: context.tr('Контакты'),
                ),
              ],
            ),
          ),
          const Expanded(
            child: TabBarView(
              children: <Widget>[
                _PasswordsTab(),
                PasskeysTab(),
                VaultNotesTab(),
                _TotpTab(),
                _ContactsTab(),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
