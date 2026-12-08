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
    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setLocal) => AlertDialog(
          title: const Text('Server address'),
          content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                    'The address of the Shawaf PC on your network. Type just the PC address (for example 192.168.1.20) for the secure console on port ${ServerSettings.secureProxyPort}, or add a port for plain http (192.168.1.20:8080).'),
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
                TextButton.icon(
                  key: const Key('trust-certificate'),
                  icon: const Icon(AppIcons.verifiedUser, size: 18),
                  label: Text(localCaTrusted ? 'PC certificate installed. Replace' : 'Install PC certificate (.crt)'),
                  onPressed: () async {
                    final picked = await FilePicker.platform.pickFiles(type: FileType.any, withData: true);
                    final bytes = picked?.files.single.bytes;
                    if (bytes == null) return;
                    final problem = await trustCaPem(utf8.decode(bytes, allowMalformed: true));
                    if (!ctx.mounted) return;
                    setLocal(() => error = problem ?? 'Certificate installed. Save the address to continue.');
                  },
                ),
              ]),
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
                  setLocal(() =>
                      error = 'Enter a server address like 192.168.1.20:8080');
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
