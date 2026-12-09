import 'dart:convert';

import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../../../core/network/trust/local_ca.dart';

import '../../../../core/config/app_config.dart';
import '../../../../core/config/server_settings.dart';
import '../../../../core/theme/app_colors.dart';
import '../../../../core/theme/app_typography.dart';
import '../../../../core/theme/app_icons.dart';

/// Shows the server this app talks to and lets the user change it. Used on phones and tablets,
/// where there is no default server on the device itself.
class ServerAddressButton extends StatefulWidget {
  const ServerAddressButton({super.key});

  @override
  State<ServerAddressButton> createState() => _ServerAddressButtonState();
}

class _ServerAddressButtonState extends State<ServerAddressButton> {
  Future<void> _edit() async {
    final controller = TextEditingController(
        text: AppConfig.hasRuntimeServer ? AppConfig.apiBaseUrl : '');
    String? error;
    // A certificate the user picked but has not confirmed yet. Nothing is trusted
    // until its fingerprint is shown and the user confirms it matches the PC.
    String? pendingPem;
    String? pendingFingerprint;
    bool fingerprintConfirmed = false;
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Server address'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    'The address of the Shawaf PC on your network. Type just the PC address (for example 192.168.1.20) for the secure console on port ${ServerSettings.secureProxyPort}. With a port (for example 192.168.1.20:8444) the app uses https once the PC certificate below is installed; plain http needs the option at the bottom.'),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  autofocus: true,
                  keyboardType: TextInputType.url,
                  autocorrect: false,
                  decoration:
                      InputDecoration(labelText: 'Server', errorText: error),
                ),
                const SizedBox(height: 8),
                if (pendingFingerprint == null) ...[
                  TextButton.icon(
                    key: const Key('trust-certificate'),
                    icon: const Icon(AppIcons.verifiedUser, size: 18),
                    label: Text(localCaTrusted
                        ? 'PC certificate installed. Replace'
                        : 'Install PC certificate (.crt)'),
                    onPressed: () async {
                      final picked = await FilePicker.platform
                          .pickFiles(type: FileType.any, withData: true);
                      final bytes = picked?.files.single.bytes;
                      if (bytes == null) return;
                      final pem = utf8.decode(bytes, allowMalformed: true);
                      final fingerprint = caFingerprintOf(pem);
                      if (!ctx.mounted) return;
                      setLocal(() {
                        if (fingerprint == null) {
                          error =
                              'That file could not be read as a certificate.';
                        } else {
                          pendingPem = pem;
                          pendingFingerprint = fingerprint;
                          fingerprintConfirmed = false;
                          error = null;
                        }
                      });
                    },
                  ),
                  if (localCaTrusted) ...[
                    Text(
                      'Installed certificate SHA-256: ${localCaFingerprint ?? ''}',
                      style: AppTypography.bodySmall
                          .copyWith(color: AppColors.textSecondary),
                    ),
                    TextButton(
                      key: const Key('forget-certificate'),
                      onPressed: () async {
                        await forgetLocalCa();
                        ServerSettings.setCaPinned(false);
                        if (!ctx.mounted) return;
                        setLocal(() =>
                            error = 'Certificate removed. This phone no longer pins the PC certificate.');
                      },
                      child: const Text('Remove installed certificate'),
                    ),
                  ],
                ] else ...[
                  Text(
                    'Check this fingerprint against the one shown on the Shawaf PC before trusting it:',
                    style: AppTypography.bodySmall
                        .copyWith(color: AppColors.textSecondary),
                  ),
                  const SizedBox(height: 4),
                  SelectableText(
                    pendingFingerprint!,
                    style: AppTypography.bodySmall,
                  ),
                  Row(
                    children: [
                      Checkbox(
                        value: fingerprintConfirmed,
                        onChanged: (v) => setLocal(
                            () => fingerprintConfirmed = v ?? false),
                      ),
                      const Expanded(
                        child: Text(
                            'It matches the fingerprint on the Shawaf PC'),
                      ),
                    ],
                  ),
                  TextButton(
                    key: const Key('confirm-certificate'),
                    onPressed: fingerprintConfirmed
                        ? () async {
                            final problem = await trustCaPem(pendingPem!,
                                confirmedFingerprint: pendingFingerprint!);
                            if (!ctx.mounted) return;
                            setLocal(() {
                              if (problem == null) {
                                ServerSettings.setCaPinned(true);
                                pendingPem = null;
                                pendingFingerprint = null;
                                error =
                                    'Certificate installed. Save the address to continue.';
                              } else {
                                error = problem;
                              }
                            });
                          }
                        : null,
                    child: const Text('Trust this certificate'),
                  ),
                ],
                const SizedBox(height: 8),
                Row(
                  children: [
                    Switch(
                      key: const Key('allow-cleartext'),
                      value: ServerSettings.allowCleartext,
                      onChanged: (v) async {
                        await ServerSettings.saveAllowCleartext(v);
                        if (!ctx.mounted) return;
                        setLocal(() {});
                      },
                    ),
                    const Expanded(
                      child: Text('Allow plain http (less secure)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx, false),
                child: const Text('Cancel')),
            TextButton(
              onPressed: () async {
                final ok = await ServerSettings.save(controller.text);
                if (!ctx.mounted) return;
                if (ok) {
                  Navigator.pop(ctx, true);
                } else {
                  setLocal(() => error = ServerSettings.allowCleartext
                      ? 'Enter a server address like 192.168.1.20:8080'
                      : 'Enter a secure (https) server address; plain http is turned off above');
                }
              },
              child: const Text('Save'),
            ),
          ],
        ),
      ),
    );
    if (saved == true && mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final has = AppConfig.hasRuntimeServer;
    return Center(
      child: TextButton.icon(
        onPressed: _edit,
        icon: const Icon(AppIcons.nvrs, size: 18),
        label: Text(
          has ? 'Server: ${AppConfig.apiBaseUrl}' : 'Set server address',
          style:
              AppTypography.bodySmall.copyWith(color: AppColors.textSecondary),
          overflow: TextOverflow.ellipsis,
        ),
      ),
    );
  }
}
