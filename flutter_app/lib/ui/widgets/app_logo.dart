import 'package:flutter/material.dart';

import '../theme/app_theme.dart';

/// The app icon (white key + blue proximity arcs), drawn from the same
/// artwork as the launcher icons (`tools/gen_app_icons.py`).
class AppLogo extends StatelessWidget {
  const AppLogo({super.key, this.size = 40});

  static const String asset = 'assets/branding/app_icon.png';

  final double size;

  @override
  Widget build(BuildContext context) {
    return Image.asset(
      asset,
      width: size,
      height: size,
      filterQuality: FilterQuality.medium,
      semanticLabel: 'WiCAN Auto-Key',
      // A missing asset must never break the screen it sits on.
      errorBuilder: (_, _, _) => Icon(Icons.key_rounded, size: size * 0.7, color: AppColors.link),
    );
  }
}

/// Small "about" footer for the bottom of the home menu: logo, name and
/// the local-only promise. Tapping it opens the About dialog (with the logo)
/// and from there the open-source licences.
class AppBrandFooter extends StatelessWidget {
  const AppBrandFooter({super.key});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(AppRadii.card),
      onTap: () => showWicanAboutDialog(context),
      child: const Padding(
        padding: EdgeInsets.symmetric(horizontal: 22, vertical: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            AppLogo(size: 28),
            SizedBox(width: 10),
            Flexible(
              child: Text(
                'WiCAN Auto-Key · local-only, no cloud',
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, color: AppColors.textTertiary),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

void showWicanAboutDialog(BuildContext context) {
  showAboutDialog(
    context: context,
    applicationName: 'WiCAN Auto-Key',
    applicationIcon: const AppLogo(size: 56),
    applicationLegalese: 'Local-only proximity key and remote for cars with a MeatPi WiCAN PRO. '
        'Nothing leaves your phone and your car.',
  );
}
