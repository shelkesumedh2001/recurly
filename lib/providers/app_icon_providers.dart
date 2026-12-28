import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../services/app_icon_service.dart';

final appIconServiceProvider =
    Provider<AppIconService>((ref) => const AppIconService());

/// The launcher icon in use right now.
final appIconProvider = FutureProvider<AppIcon>(
  (ref) => ref.watch(appIconServiceProvider).current(),
);
