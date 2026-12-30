import 'package:flutter/services.dart';

/// The launcher icons a user can choose between. The enum names are the ids
/// used on the platform side (AppActivity.kt).
enum AppIcon {
  hourglass('Hourglass', 'assets/images/app_icons/hourglass.png'),
  calendar('Calendar', 'assets/images/app_icons/calendar.png');

  const AppIcon(this.label, this.asset);

  final String label;
  final String asset;
}

/// Reads and changes the launcher icon. Android itself stores the choice, so
/// there is no preference to keep in step with it.
class AppIconService {
  const AppIconService();

  static const channel = MethodChannel('monthglass/app_icon');

  Future<AppIcon> current() async {
    final id = await channel.invokeMethod<String>('getIcon');
    return AppIcon.values.asNameMap()[id] ?? AppIcon.hourglass;
  }

  Future<void> select(AppIcon icon) =>
      channel.invokeMethod<void>('setIcon', icon.name);
}
