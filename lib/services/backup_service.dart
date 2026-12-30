import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:clock/clock.dart';
import 'package:file_picker/file_picker.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../models/budget.dart';
import '../models/credit_card.dart';
import '../models/custom_category.dart';
import '../models/subscription.dart';
import '../utils/changelog.dart';
import '../utils/split_copies.dart';
import '../utils/sync_time.dart';
import 'account_ledger.dart';
import 'budget_service.dart';
import 'credit_card_service.dart';
import 'custom_category_service.dart';
import 'database_service.dart';
import 'sync_queue.dart';
import 'sync_service.dart';

/// What a restore actually imported, for the confirmation toast.
class BackupRestoreResult {
  const BackupRestoreResult({
    required this.subscriptions,
    required this.categories,
    required this.cards,
    required this.budgetRestored,
    required this.skipped,
    this.partnerCopies = 0,
  });

  final int subscriptions;
  final int categories;
  final int cards;
  final bool budgetRestored;

  /// Entries that failed to parse and were left out (rest still imports).
  final int skipped;

  /// Copies of a household partner's split subs found in the file and left
  /// out on purpose: they come from the partner's own data.
  final int partnerCopies;

  String get summary {
    final parts = <String>[
      '$subscriptions subscription${subscriptions == 1 ? '' : 's'}',
      if (categories > 0)
        '$categories categor${categories == 1 ? 'y' : 'ies'}',
      if (cards > 0) '$cards card${cards == 1 ? '' : 's'}',
      if (budgetRestored) 'budget',
    ];
    final notes = [
      if (partnerCopies > 0)
        '$partnerCopies shared by household members left out',
      if (skipped > 0) '$skipped entries skipped',
    ];
    final base = 'Restored ${parts.join(', ')}';
    return notes.isEmpty ? base : '$base (${notes.join('; ')})';
  }
}

/// Full-fidelity JSON backup and restore of the user's data:
/// all subscriptions (active, archived, recently deleted), custom
/// categories, credit cards, and budget settings.
///
/// Restore is a MERGE: entries in the file overwrite entries with the same
/// id; nothing that isn't in the file gets deleted. Restored subscriptions
/// get `updatedAt = now` so a signed-in user's next sync pushes the
/// restored data instead of having last-write-wins discard it.
class BackupService {
  factory BackupService() => _instance;
  BackupService._();
  static final BackupService _instance = BackupService._();

  static const int formatVersion = 1;

  /// Identifies the file format, not the app's display name. Changing it would
  /// make every existing backup unreadable.
  static const String _formatId = 'recurly';

  /// Refuse absurdly large files before decoding (backup files are KBs).
  static const int _maxFileBytes = 10 * 1024 * 1024;

  /// Build the backup JSON string.
  String buildBackupJson() {
    final now = clock.now();
    final payload = <String, dynamic>{
      'app': _formatId,
      'formatVersion': formatVersion,
      'exportedAt': now.toIso8601String(),
      'appBuild': kAppBuild,
      // Whose data this is: restore uses it to tell the owner's subs from
      // the partner copies the file also holds.
      'ownerUid': _signedInUid() ?? AccountLedger().dataOwner,
      'subscriptions': DatabaseService()
          .getAllSubscriptions()
          .map((s) => s.toJson())
          .toList(),
      'customCategories': CustomCategoryService()
          .getAllCustomCategories()
          .map(_categoryToJson)
          .toList(),
      'creditCards':
          CreditCardService().getAllCards().map(_cardToJson).toList(),
      'budget': _budgetToJson(BudgetService().getSettings()),
    };
    return const JsonEncoder.withIndent('  ').convert(payload);
  }

  /// Write the backup to a temp file and open the system share sheet.
  Future<void> shareBackup() async {
    final json = buildBackupJson();
    final directory = await getTemporaryDirectory();
    final stamp = DateFormat('yyyy-MM-dd').format(clock.now());
    final file = File('${directory.path}/monthglass-backup-$stamp.json');
    await file.writeAsString(json);
    await Share.shareXFiles(
      [XFile(file.path, mimeType: 'application/json')],
    );
  }

  /// Let the user pick a backup file and merge it in.
  ///
  /// Returns null if the picker was cancelled. Throws [FormatException]
  /// with a user-readable message when the file isn't a Monthglass backup.
  Future<BackupRestoreResult?> restoreFromFile() async {
    final picked = await FilePicker.pickFiles();
    final path = picked?.files.single.path;
    if (path == null) return null;

    final file = File(path);
    if (await file.length() > _maxFileBytes) {
      throw const FormatException('That file is too large to be a backup.');
    }

    return restoreFromJsonString(await file.readAsString());
  }

  /// The signed-in account, or null (signed out / Firebase not set up).
  static String? _signedInUid() {
    try {
      return FirebaseAuth.instance.currentUser?.uid;
    } catch (_) {
      return null;
    }
  }

  /// Validate and merge a backup JSON string (also the unit-test seam;
  /// [myUid] defaults to the signed-in account).
  Future<BackupRestoreResult> restoreFromJsonString(
    String json, {
    String? myUid,
  }) async {
    final Map<String, dynamic> data;
    try {
      data = jsonDecode(json) as Map<String, dynamic>;
    } catch (_) {
      throw const FormatException("That file isn't a Monthglass backup.");
    }
    if (data['app'] != _formatId || data['subscriptions'] is! List) {
      throw const FormatException("That file isn't a Monthglass backup.");
    }
    if ((data['formatVersion'] as num? ?? 0) > formatVersion) {
      throw const FormatException(
        'This backup was made by a newer version of Monthglass — '
        'update the app to restore it.',
      );
    }

    // Check every part before writing any: a damaged file must not be
    // restored halfway.
    bool isListOrAbsent(Object? part) => part == null || part is List;
    if (!isListOrAbsent(data['customCategories']) ||
        !isListOrAbsent(data['creditCards']) ||
        (data['budget'] != null && data['budget'] is! Map)) {
      throw const FormatException(
        'This backup file is damaged. Nothing was restored.',
      );
    }

    return _merge(data, myUid: myUid ?? _signedInUid());
  }

  Future<BackupRestoreResult> _merge(
    Map<String, dynamic> data, {
    required String? myUid,
  }) async {
    var skipped = 0;
    final now = clock.now();

    // Subscriptions: upsert by id. Bump updatedAt so LWW sync pushes the
    // restored version instead of resurrecting whatever remote holds.
    final parsed = <Subscription>[];
    for (final raw in data['subscriptions'] as List) {
      try {
        parsed.add(Subscription.fromJson(raw as Map<String, dynamic>));
      } catch (_) {
        skipped++;
      }
    }
    // Only the backup owner's own subs, re-owned to this account.
    final account = myUid ?? AccountLedger().dataOwner;
    final plan = planRestore(
      parsed,
      backupOwner: backupOwnerOf(data, parsed),
      myUid: account,
      existing: DatabaseService().getSubscriptionById,
    );
    final partnerCopies = plan.skipped;

    if (account != null) {
      final ids = {for (final sub in plan.write) sub.id};
      await SyncQueue().cancelDeletes(account, ids);
    }

    var subCount = 0;
    for (final sub in plan.write) {
      try {
        // Its split is brought in line with the account's at the next sync.
        final current = DatabaseService().getSubscriptionById(sub.id);
        final restored = sub.copyWith(
          updatedAt: userTime(previous: current?.updatedAt, now: now),
        );
        final stored = DatabaseService().updateSubscription(restored);
        if (account != null) {
          await SyncQueue().enqueuePush(
            account,
            sub.id,
            // Another account may sign in here first.
            data: myUid == null ? restored.toJson() : null,
            restored: true,
          );
        }
        await stored;
        subCount++;
      } catch (_) {
        skipped++;
      }
    }

    var catCount = 0;
    for (final raw in (data['customCategories'] as List?) ?? const []) {
      try {
        await CustomCategoryService()
            .updateCategory(_categoryFromJson(raw as Map<String, dynamic>));
        catCount++;
      } catch (_) {
        skipped++;
      }
    }

    // Give restored categories to the signed-in account's other devices.
    final uid = SyncService().currentUid;
    if (uid != null && catCount > 0) {
      unawaited(SyncService().categorySync.syncAll(uid).catchError(
            (Object e) => debugPrint('Category sync after restore failed: $e'),
          ),);
    }

    var cardCount = 0;
    for (final raw in (data['creditCards'] as List?) ?? const []) {
      try {
        await CreditCardService()
            .updateCard(_cardFromJson(raw as Map<String, dynamic>));
        cardCount++;
      } catch (_) {
        skipped++;
      }
    }

    var budgetRestored = false;
    final budgetRaw = data['budget'];
    if (budgetRaw is Map<String, dynamic>) {
      try {
        await BudgetService().saveSettings(_budgetFromJson(budgetRaw));
        budgetRestored = true;
      } catch (_) {
        skipped++;
      }
    }

    return BackupRestoreResult(
      subscriptions: subCount,
      categories: catCount,
      cards: cardCount,
      budgetRestored: budgetRestored,
      skipped: skipped,
      partnerCopies: partnerCopies,
    );
  }

  // --- per-model JSON (subscription has its own toJson/fromJson) ---

  Map<String, dynamic> _categoryToJson(CustomCategory c) => c.toJson();

  // Restored categories win over synced copies (stamped now) and get
  // pushed to the signed-in account on its next sync.
  CustomCategory _categoryFromJson(Map<String, dynamic> json) =>
      CustomCategory.fromJson(json).copyWith(updatedAt: DateTime.now());

  Map<String, dynamic> _cardToJson(CreditCardInfo c) => {
        'id': c.id,
        'name': c.name,
        'cutoffDay': c.cutoffDay,
        'dueDay': c.dueDay,
        'colorHex': c.colorHex,
        'createdAt': c.createdAt.toIso8601String(),
      };

  CreditCardInfo _cardFromJson(Map<String, dynamic> json) => CreditCardInfo(
        id: json['id'] as String,
        name: json['name'] as String,
        cutoffDay: (json['cutoffDay'] as num).toInt().clamp(1, 31),
        dueDay: (json['dueDay'] as num).toInt().clamp(1, 31),
        colorHex: json['colorHex'] as String?,
        createdAt: DateTime.tryParse(json['createdAt'] as String? ?? ''),
      );

  Map<String, dynamic> _budgetToJson(BudgetSettings b) => {
        'overallMonthlyBudget': b.overallMonthlyBudget,
        'budgetAlertsEnabled': b.budgetAlertsEnabled,
        'warningThreshold': b.warningThreshold,
        'categoryBudgets': b.categoryBudgets,
        'currency': b.currency,
      };

  BudgetSettings _budgetFromJson(Map<String, dynamic> json) => BudgetSettings(
        overallMonthlyBudget: (json['overallMonthlyBudget'] as num?)?.toDouble(),
        budgetAlertsEnabled: json['budgetAlertsEnabled'] as bool? ?? true,
        warningThreshold:
            ((json['warningThreshold'] as num?)?.toDouble() ?? 0.75)
                .clamp(0.1, 1.0),
        categoryBudgets: (json['categoryBudgets'] as Map?)?.map(
          (k, v) => MapEntry(k as String, (v as num).toDouble()),
        ),
        currency: json['currency'] as String?,
      );
}
