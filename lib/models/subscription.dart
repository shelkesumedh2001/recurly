import 'package:clock/clock.dart';
import 'package:hive/hive.dart';

import '../utils/billing_cycle.dart' as cycles;
import '../utils/money.dart';
import 'enums.dart';
import 'exchange_rate.dart';

part 'subscription.g.dart';

/// A choice of who sees a sub, the whole household or only those it is split
/// with, and when it was made. See [Subscription.sharingChosenAt].
typedef SharingChoice = ({bool withAll, DateTime? at});

/// The time of a choice that was never made, or made before 1.1.0, which
/// didn't note when: earlier than any other.
final DateTime neverChosen = DateTime.utc(2020).toLocal();

/// The choice that counts, of two: the later one. Of two from the same moment,
/// the one to hide the sub.
SharingChoice laterChoice(SharingChoice a, SharingChoice b) {
  final timeA = a.at;
  final timeB = b.at;
  if (timeA == null || timeB == null) return timeA == null ? b : a;
  if (timeA.isAtSameMomentAs(timeB)) return a.withAll ? b : a;
  return timeA.isAfter(timeB) ? a : b;
}

@HiveType(typeId: 0)
class Subscription extends HiveObject { // For recently deleted feature

  Subscription({
    required this.id,
    required this.name,
    required this.price,
    this.currency = 'USD',
    required this.billingCycle,
    required this.firstBillDate,
    required this.category,
    this.logoUrl,
    this.color,
    this.notes,
    this.isArchived = false,
    required this.createdAt,
    this.sharedWith,
    this.deletedAt,
    this.isFreeTrial = false,
    this.trialEndDate,
    this.priceAfterTrial,
    this.updatedAt,
    this.ownerUid,
    bool householdVisible = true,
    this.splitWith,
    this.priceHistory,
    this.customDays,
    this.cardId,
    this.customCategoryId,
    this.archivedAt,
    this.paymentMethod,
    bool? sharedWithAll,
    DateTime? sharingChosenAt,
  })  : sharingFromBefore = sharedWithAll == null,
        sharedWithAll = sharedWithAll ?? householdVisible,
        sharingChosenAt = _toMilliseconds(
          sharingChosenAt ??
              // Hidden before 1.1.0, which didn't record when: it can't have
              // been later than the last change.
              (sharedWithAll ?? householdVisible
                  ? null
                  : updatedAt ?? createdAt),
        );

  /// Create from JSON (Firebase)
  factory Subscription.fromJson(Map<String, dynamic> json) {
    final createdAt = DateTime.parse(json['createdAt'] as String);
    final updatedAt = json['updatedAt'] != null
        ? DateTime.parse(json['updatedAt'] as String).toLocal()
        : null;
    final sharing = _sharingIn(json, changedAt: updatedAt ?? createdAt);
    return Subscription(
      id: json['id'] as String,
      name: json['name'] as String,
      price: (json['price'] as num).toDouble(),
      currency: json['currency'] as String? ?? 'USD',
      billingCycle: BillingCycle.values.firstWhere(
        (e) => e.name == json['billingCycle'],
      ),
      firstBillDate: DateTime.parse(json['firstBillDate'] as String),
      category: SubscriptionCategory.values.firstWhere(
        (e) => e.categoryName == json['category'],
      ),
      logoUrl: json['logoUrl'] as String?,
      color: json['color'] as String?,
      notes: json['notes'] as String?,
      isArchived: json['isArchived'] as bool? ?? false,
      createdAt: createdAt,
      sharedWith: (json['sharedWith'] as List<dynamic>?)?.cast<String>(),
      deletedAt: json['deletedAt'] != null
          ? DateTime.parse(json['deletedAt'] as String)
          : null,
      isFreeTrial: json['isFreeTrial'] as bool? ?? false,
      trialEndDate: json['trialEndDate'] != null
          ? DateTime.parse(json['trialEndDate'] as String)
          : null,
      priceAfterTrial: json['priceAfterTrial'] != null
          ? (json['priceAfterTrial'] as num).toDouble()
          : null,
      updatedAt: updatedAt,
      ownerUid: json['ownerUid'] as String?,
      splitWith: (json['splitWith'] as List<dynamic>?)
          ?.map((e) => Map<String, dynamic>.from(e as Map))
          .toList(),
      priceHistory: _validPriceHistory(json['priceHistory']),
      customDays: json['customDays'] as int?,
      cardId: json['cardId'] as String?,
      customCategoryId: json['customCategoryId'] as String?,
      archivedAt: json['archivedAt'] != null
          ? DateTime.tryParse(json['archivedAt'] as String)
          : null,
      paymentMethod: json['paymentMethod'] as String?,
      sharedWithAll: sharing.withAll,
      sharingChosenAt: sharing.at,
    )..sharingFromBefore = json['sharedWithAll'] == null;
  }

  /// The choice of who sees the sub in [json], last changed at [changedAt].
  static SharingChoice _sharingIn(
    Map<String, dynamic> json, {
    required DateTime changedAt,
  }) {
    final visible = json['householdVisible'] as bool? ?? true;
    final withAll = json['sharedWithAll'] as bool?;
    if (withAll == null) return (withAll: visible, at: null);

    final at = DateTime.tryParse(json['sharingChosenAt'] as String? ?? '');
    // Versions before 1.1.0 only know the first field and leave the others as
    // they were. They also write times without a time zone.
    final lastSavedByOld = !'${json['updatedAt']}'.endsWith('Z');
    return !visible && (withAll || lastSavedByOld)
        ? (
            withAll: false,
            at: at == null || changedAt.isAfter(at) ? changedAt : at,
          )
        : (withAll: withAll, at: at);
  }

  /// [time] as exact as Hive stores it, so that it still equals the one in the
  /// account after a restart.
  static DateTime? _toMilliseconds(DateTime? time) => time == null
      ? null
      : DateTime.fromMillisecondsSinceEpoch(time.millisecondsSinceEpoch);

  /// Entries without a usable price or date (a damaged backup) are dropped;
  /// they would break every screen that shows price changes.
  static List<Map<String, dynamic>>? _validPriceHistory(Object? raw) {
    if (raw is! List) return null;
    return [
      for (final e in raw)
        if (e is Map &&
            e['price'] is num &&
            e['date'] is String &&
            DateTime.tryParse(e['date'] as String) != null)
          Map<String, dynamic>.from(e),
    ];
  }

  @HiveField(0)
  final String id;

  @HiveField(1)
  String name;

  @HiveField(2)
  double price;

  @HiveField(3)
  String currency;

  @HiveField(4)
  BillingCycle billingCycle;

  @HiveField(5)
  DateTime firstBillDate;

  @HiveField(6)
  SubscriptionCategory category;

  @HiveField(7)
  String? logoUrl;

  @HiveField(8)
  String? color;

  @HiveField(9)
  String? notes;

  @HiveField(10)
  bool isArchived;

  @HiveField(11)
  DateTime createdAt;

  @HiveField(12)
  List<String>? sharedWith;

  @HiveField(13)
  DateTime? deletedAt;

  // Phase 5.5: Free Trial Tracker fields
  @HiveField(14)
  bool isFreeTrial;

  @HiveField(15)
  DateTime? trialEndDate;

  @HiveField(16)
  double? priceAfterTrial;

  @HiveField(17)
  DateTime? updatedAt;

  // Phase 5: Cloud sync & household fields
  @HiveField(18)
  String? ownerUid;

  /// Whether the household can read it: it is shared with everyone, or split
  /// with someone who has to see it. Follows from the two, and is stored for
  /// the security rules and versions before 1.1.0.
  @HiveField(19)
  bool get householdVisible => sharedWithAll || isSplit;

  @HiveField(20)
  List<Map<String, dynamic>>? splitWith;

  @HiveField(21)
  List<Map<String, dynamic>>? priceHistory;

  /// Days between bills when [billingCycle] == [BillingCycle.custom]. Null
  /// for non-custom cycles. Range expected 1..365 (UI enforces).
  @HiveField(22)
  int? customDays;

  /// Credit card this sub is charged to (CreditCardInfo.id). Cards are
  /// local-only; on a device without this card id, no card info is shown.
  @HiveField(23)
  String? cardId;

  /// User-made category (CustomCategory.id) this sub is filed under.
  /// Custom categories are local to the device (and backups); where the id
  /// doesn't resolve — another device, a partner's copy, an older app —
  /// [category] is the fallback, which is `other` for custom picks.
  @HiveField(24)
  String? customCategoryId;

  /// When the sub was archived (null while active, and for subs archived
  /// before 1.0.6, which have no recorded end). Spending history counts an
  /// archived sub's bills up to this day.
  @HiveField(25)
  DateTime? archivedAt;

  /// How this sub is paid when it isn't on a tracked card: the id of a
  /// PaymentMethod (e.g. 'upi'). Null when not set or when [cardId] is.
  @HiveField(26)
  String? paymentMethod;

  // 27 was another way to store this in test versions of 1.1.0.

  /// The user's choice: the whole household sees it, or only those it is split
  /// with. It outlasts a split.
  @HiveField(28)
  final bool sharedWithAll;

  /// When [sharedWithAll] was chosen; the later choice counts. If it was for
  /// all subs at once, that can be before this one was added. Null for a sub
  /// that is shared since before 1.1.0, as any choice made since is later.
  ///
  /// Not [updatedAt]: that says when something else was changed, on a device
  /// which may not have heard of the choice.
  @HiveField(29)
  final DateTime? sharingChosenAt;

  /// Whether this was stored by a version before 1.1.0 and hasn't been changed
  /// since. [sharingChosenAt] is a guess then: all that is known is what held
  /// at this version. Not stored itself.
  bool sharingFromBefore;

  SharingChoice get sharing => (withAll: sharedWithAll, at: sharingChosenAt);

  /// Whether the owner splits it with someone, also while that waits to be
  /// accepted.
  bool get isSplit => splitWith?.isNotEmpty ?? false;

  /// Whether this subscription has any recorded price changes
  bool get hasPriceHistory => priceHistory != null && priceHistory!.isNotEmpty;

  /// The most recent price change entry, or null
  Map<String, dynamic>? get lastPriceChange =>
      hasPriceHistory ? priceHistory!.last : null;

  /// Calculate the next bill date based on billing cycle.
  ///
  /// For trial subscriptions, billing doesn't start at `firstBillDate` — it
  /// starts when the trial ends. The trial-end day IS the first paid bill,
  /// so a sub with `trialEndDate = May 1` bills on May 1, then by cycle.
  DateTime get nextBillDate {
    // clock.now() == DateTime.now() in production; golden/unit tests pin it
    // with withClock(Clock.fixed(...)) so date-derived UI is deterministic.
    final now = clock.now();
    final today = DateTime(now.year, now.month, now.day);

    // A trial that is still active (or ends today) bills first on trial end.
    if (isFreeTrial &&
        trialEndDate != null &&
        !_billAnchor.isBefore(today)) {
      return _billAnchor;
    }

    // firstBillDate is when the subscription started (the initial payment),
    // so a sub starting today renews one cycle from now.
    return billsFrom(cycles.addCalendarDays(today, 1)).first;
  }

  /// The day the billing chain starts: [firstBillDate], or the trial end for
  /// free trials, where the first charge lands.
  DateTime get _billAnchor {
    final start =
        isFreeTrial && trialEndDate != null ? trialEndDate! : firstBillDate;
    return DateTime(start.year, start.month, start.day);
  }

  /// The day of the month a monthly sub bills on. [nextBillDate] can show an
  /// earlier day in a short month.
  int get billingDay => _billAnchor.day;

  /// Every bill on or after [from] (a date without a time), in order and
  /// without end.
  Iterable<DateTime> billsFrom(DateTime from) => cycles.billsFrom(
        billingCycle,
        _billAnchor,
        from,
        customDays: customDays,
      );

  /// Projected bill dates from [nextBillDate] through [end] (inclusive),
  /// honoring the billing cycle — including custom day counts, which
  /// callers hand-rolling "+1 month" math get wrong.
  List<DateTime> upcomingRenewals(DateTime end) =>
      billsFrom(nextBillDate).takeWhile((bill) => !bill.isAfter(end)).toList();

  /// Bill dates that fall inside [start, end] (both inclusive), walking
  /// the billing chain from its anchor — [firstBillDate] (the initial
  /// payment) or, for free trials, the trial-end date where the first
  /// charge lands. Unlike [upcomingRenewals] this also reconstructs
  /// charges already in the past.
  List<DateTime> renewalsInRange(DateTime start, DateTime end) =>
      billsFrom(start).takeWhile((bill) => !bill.isAfter(end)).toList();

  /// What one renewal actually charges: the price, or the post-trial
  /// price for free trials (0 if unknown — free means free).
  double get chargePerRenewal =>
      isFreeTrial ? (priceAfterTrial ?? price) : price;

  /// Days until the next renewal
  int get daysUntilRenewal =>
      cycles.calendarDaysBetween(clock.now(), nextBillDate);

  /// What this sub costs per bill right now: [price] during a trial (or
  /// for a normal sub), the post-trial price once the trial has ended.
  /// Expired trials keep `isFreeTrial` until the user confirms they're
  /// still subscribed (or archives), but they're charged from trial end,
  /// so every total must count what's actually being paid.
  double get currentPrice => isTrialExpired ? chargePerRenewal : price;

  /// Convert price to monthly equivalent for comparison.
  ///
  /// For custom cycles, computes from [customDays] using avg month length
  /// (30.44 days). E.g. customDays=14 → ~2.17 bills per month.
  double get monthlyEquivalent => monthlyEquivalentOf(currentPrice);

  /// Monthly equivalent of an arbitrary per-bill [amount] on this sub's
  /// cycle (price deltas, post-trial price, split shares).
  double monthlyEquivalentOf(double amount) {
    if (billingCycle == BillingCycle.custom &&
        customDays != null &&
        customDays! > 0) {
      return amount * (30.44 / customDays!);
    }
    return amount * billingCycle.getMonthlyMultiplier();
  }

  /// Get renewal urgency status for color coding
  RenewalUrgency get renewalUrgency {
    final days = daysUntilRenewal;
    if (days < 7) return RenewalUrgency.urgent;
    if (days < 14) return RenewalUrgency.warning;
    return RenewalUrgency.normal;
  }

  /// Currency symbol helper
  String get currencySymbol => CurrencyInfo.getSymbol(currency);

  /// Formatted price string (what's billed now — see [currentPrice]).
  String get formattedPrice => formatAmount(currentPrice);

  /// [amount] in this sub's currency, e.g. "\$12.99".
  String formatAmount(double amount) =>
      formatMoney(amount, currencySymbol, currencyCode: currency);

  /// Convert to JSON for Firebase
  Map<String, dynamic> toJson() {
    return {
      'id': id,
      'name': name,
      'price': price,
      'currency': currency,
      'billingCycle': billingCycle.name,
      'firstBillDate': firstBillDate.toIso8601String(),
      'category': category.categoryName,
      'logoUrl': logoUrl,
      'color': color,
      'notes': notes,
      'isArchived': isArchived,
      'createdAt': createdAt.toIso8601String(),
      'sharedWith': sharedWith,
      'deletedAt': deletedAt?.toIso8601String(),
      'isFreeTrial': isFreeTrial,
      'trialEndDate': trialEndDate?.toIso8601String(),
      'priceAfterTrial': priceAfterTrial,
      // In UTC: devices in different time zones compare it.
      'updatedAt': updatedAt?.toUtc().toIso8601String(),
      'ownerUid': ownerUid,
      'householdVisible': householdVisible,
      'splitWith': splitWith,
      'priceHistory': priceHistory,
      'customDays': customDays,
      'cardId': cardId,
      'customCategoryId': customCategoryId,
      'archivedAt': archivedAt?.toIso8601String(),
      'paymentMethod': paymentMethod,
      'sharedWithAll': sharedWithAll,
      'sharingChosenAt': sharingChosenAt?.toUtc().toIso8601String(),
    };
  }

  /// Copy with method for updates
  Subscription copyWith({
    String? id,
    String? name,
    double? price,
    String? currency,
    BillingCycle? billingCycle,
    DateTime? firstBillDate,
    SubscriptionCategory? category,
    String? logoUrl,
    String? color,
    String? notes,
    bool clearNotes = false,
    bool? isArchived,
    DateTime? createdAt,
    List<String>? sharedWith,
    DateTime? deletedAt,
    bool clearDeletedAt = false,
    bool? isFreeTrial,
    DateTime? trialEndDate,
    double? priceAfterTrial,
    bool clearTrialEndDate = false,
    bool clearPriceAfterTrial = false,
    DateTime? updatedAt,
    String? ownerUid,
    List<Map<String, dynamic>>? splitWith,
    bool clearSplitWith = false,
    List<Map<String, dynamic>>? priceHistory,
    bool clearPriceHistory = false,
    int? customDays,
    bool clearCustomDays = false,
    String? cardId,
    bool clearCardId = false,
    String? customCategoryId,
    bool clearCustomCategoryId = false,
    DateTime? archivedAt,
    bool clearArchivedAt = false,
    String? paymentMethod,
    bool clearPaymentMethod = false,
    SharingChoice? sharing,
  }) {
    return Subscription(
      id: id ?? this.id,
      name: name ?? this.name,
      price: price ?? this.price,
      currency: currency ?? this.currency,
      billingCycle: billingCycle ?? this.billingCycle,
      firstBillDate: firstBillDate ?? this.firstBillDate,
      category: category ?? this.category,
      logoUrl: logoUrl ?? this.logoUrl,
      color: color ?? this.color,
      notes: clearNotes ? null : (notes ?? this.notes),
      isArchived: isArchived ?? this.isArchived,
      createdAt: createdAt ?? this.createdAt,
      sharedWith: sharedWith ?? this.sharedWith,
      deletedAt: clearDeletedAt ? null : (deletedAt ?? this.deletedAt),
      isFreeTrial: isFreeTrial ?? this.isFreeTrial,
      trialEndDate: clearTrialEndDate ? null : (trialEndDate ?? this.trialEndDate),
      priceAfterTrial: clearPriceAfterTrial
          ? null
          : (priceAfterTrial ?? this.priceAfterTrial),
      updatedAt: updatedAt ?? this.updatedAt,
      ownerUid: ownerUid ?? this.ownerUid,
      splitWith: clearSplitWith ? null : (splitWith ?? this.splitWith),
      priceHistory: clearPriceHistory ? null : (priceHistory ?? this.priceHistory),
      customDays: clearCustomDays ? null : (customDays ?? this.customDays),
      cardId: clearCardId ? null : (cardId ?? this.cardId),
      customCategoryId: clearCustomCategoryId
          ? null
          : (customCategoryId ?? this.customCategoryId),
      archivedAt: clearArchivedAt ? null : (archivedAt ?? this.archivedAt),
      paymentMethod:
          clearPaymentMethod ? null : (paymentMethod ?? this.paymentMethod),
      sharedWithAll: (sharing ?? this.sharing).withAll,
      sharingChosenAt: (sharing ?? this.sharing).at,
    )..sharingFromBefore =
        sharingFromBefore && sharing == null && updatedAt == null;
  }

  /// This sub, split and shown to the household the way [current] is now.
  Subscription sharedLike(Subscription current) => copyWith(
        splitWith: current.splitWith,
        clearSplitWith: !current.isSplit,
        sharing: current.sharing,
      );

  /// Days until trial ends (for free trials)
  int get daysUntilTrialEnds {
    if (!isFreeTrial || trialEndDate == null) return -1;
    return cycles.calendarDaysBetween(clock.now(), trialEndDate!);
  }

  /// The sub as a regular paid subscription after its trial: billed at
  /// the post-trial price, on the chain that starts at trial end.
  Subscription convertedFromTrial() {
    if (!isFreeTrial) return this;
    final end = trialEndDate;
    return copyWith(
      price: chargePerRenewal,
      isFreeTrial: false,
      clearTrialEndDate: true,
      clearPriceAfterTrial: true,
      firstBillDate:
          end != null ? DateTime(end.year, end.month, end.day) : firstBillDate,
    );
  }

  /// Check if trial has expired (date-only comparison — a trial ending today
  /// is not expired until tomorrow, matching `trialStatusText`'s "Trial ends today").
  bool get isTrialExpired => isTrialExpiredAt(clock.now());

  /// Date-only expiry check with injectable `now` (for tests).
  bool isTrialExpiredAt(DateTime now) {
    if (!isFreeTrial || trialEndDate == null) return false;
    final today = DateTime(now.year, now.month, now.day);
    final end = DateTime(trialEndDate!.year, trialEndDate!.month, trialEndDate!.day);
    return today.isAfter(end);
  }

  /// Get trial status text
  String get trialStatusText {
    if (!isFreeTrial) return '';
    if (trialEndDate == null) return 'Free Trial';

    final days = daysUntilTrialEnds;
    if (days < 0) return 'Trial Expired';
    if (days == 0) return 'Trial ends today';
    if (days == 1) return 'Trial ends tomorrow';
    return 'Trial ends in $days days';
  }
}

/// Renewal urgency for color coding
enum RenewalUrgency {
  urgent, // < 7 days
  warning, // 7-14 days
  normal, // > 14 days
}
