import 'package:clock/clock.dart';
import 'package:hive/hive.dart';

import '../utils/billing_cycle.dart';
import '../utils/money.dart';
import 'enums.dart';

part 'subscription.g.dart';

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
    this.householdVisible = true,
    this.splitWith,
    this.priceHistory,
    this.customDays,
    this.cardId,
    this.customCategoryId,
    this.archivedAt,
    this.paymentMethod,
  });

  /// Create from JSON (Firebase)
  factory Subscription.fromJson(Map<String, dynamic> json) {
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
      createdAt: DateTime.parse(json['createdAt'] as String),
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
      updatedAt: json['updatedAt'] != null
          ? DateTime.parse(json['updatedAt'] as String)
          : null,
      ownerUid: json['ownerUid'] as String?,
      householdVisible: json['householdVisible'] as bool? ?? true,
      splitWith: (json['splitWith'] as List<dynamic>?)
          ?.map((e) => Map<String, dynamic>.from(e as Map))
          .toList(),
      priceHistory: (json['priceHistory'] as List<dynamic>?)
          ?.map((e) => Map<String, dynamic>.from(e as Map))
          .toList(),
      customDays: json['customDays'] as int?,
      cardId: json['cardId'] as String?,
      customCategoryId: json['customCategoryId'] as String?,
      archivedAt: json['archivedAt'] != null
          ? DateTime.tryParse(json['archivedAt'] as String)
          : null,
      paymentMethod: json['paymentMethod'] as String?,
    );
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

  @HiveField(19)
  bool householdVisible;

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

  /// Whether this subscription has any recorded price changes
  bool get hasPriceHistory => priceHistory != null && priceHistory!.isNotEmpty;

  /// The most recent price change entry, or null
  Map<String, dynamic>? get lastPriceChange =>
      hasPriceHistory ? priceHistory!.last : null;

  /// The amount of the last price change (current price minus last recorded price)
  double get lastPriceChangeAmount {
    if (!hasPriceHistory) return 0;
    final oldPrice = (lastPriceChange!['price'] as num).toDouble();
    return price - oldPrice;
  }

  /// The percentage of the last price change
  double get lastPriceChangePercent {
    if (!hasPriceHistory) return 0;
    final oldPrice = (lastPriceChange!['price'] as num).toDouble();
    if (oldPrice == 0) return 0;
    return ((price - oldPrice) / oldPrice) * 100;
  }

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

    // Trial path: billing chain anchors on trialEndDate, not firstBillDate.
    if (isFreeTrial && trialEndDate != null) {
      final trialEnd = DateTime(
        trialEndDate!.year,
        trialEndDate!.month,
        trialEndDate!.day,
      );
      if (!trialEnd.isBefore(today)) {
        // Trial is still active (or ends today) — first bill is on trial-end.
        return trialEnd;
      }
      // Trial already ended; advance from trial-end by one or more cycles.
      var nextDate = trialEnd;
      while (!nextDate.isAfter(today)) {
        nextDate = addOneCycle(billingCycle, nextDate, customDays: customDays);
      }
      return nextDate;
    }

    var nextDate = DateTime(firstBillDate.year, firstBillDate.month, firstBillDate.day);

    // If start date is in the future, return it directly
    if (nextDate.isAfter(today)) {
      return nextDate;
    }

    // Keep adding billing cycles until we're in the future.
    // The firstBillDate represents when the subscription started (initial payment),
    // so the NEXT renewal is always at least one billing cycle after that.
    // If firstBillDate is today, the next renewal is one cycle from now.
    while (!nextDate.isAfter(today)) {
      nextDate = addOneCycle(billingCycle, nextDate, customDays: customDays);
    }

    return nextDate;
  }

  /// Projected bill dates from [nextBillDate] through [end] (inclusive),
  /// honoring the billing cycle — including custom day counts, which
  /// callers hand-rolling "+1 month" math get wrong.
  List<DateTime> upcomingRenewals(DateTime end) {
    final dates = <DateTime>[];
    var next = nextBillDate;
    while (!next.isAfter(end)) {
      dates.add(next);
      next = addOneCycle(billingCycle, next, customDays: customDays);
    }
    return dates;
  }

  /// Bill dates that fall inside [start, end] (both inclusive), walking
  /// the billing chain from its anchor — [firstBillDate] (the initial
  /// payment) or, for free trials, the trial-end date where the first
  /// charge lands. Unlike [upcomingRenewals] this also reconstructs
  /// charges already in the past.
  List<DateTime> renewalsInRange(DateTime start, DateTime end) {
    final DateTime anchor;
    if (isFreeTrial && trialEndDate != null) {
      anchor = DateTime(
        trialEndDate!.year,
        trialEndDate!.month,
        trialEndDate!.day,
      );
    } else {
      anchor = DateTime(
        firstBillDate.year,
        firstBillDate.month,
        firstBillDate.day,
      );
    }

    final dates = <DateTime>[];
    var next = anchor;
    while (!next.isAfter(end)) {
      if (!next.isBefore(start)) dates.add(next);
      next = addOneCycle(billingCycle, next, customDays: customDays);
    }
    return dates;
  }

  /// What one renewal actually charges: the price, or the post-trial
  /// price for free trials (0 if unknown — free means free).
  double get chargePerRenewal =>
      isFreeTrial ? (priceAfterTrial ?? price) : price;

  /// Days until the next renewal
  int get daysUntilRenewal {
    final now = clock.now();
    final today = DateTime(now.year, now.month, now.day);
    final next = DateTime(nextBillDate.year, nextBillDate.month, nextBillDate.day);
    return next.difference(today).inDays;
  }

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
  String get currencySymbol {
    switch (currency) {
      case 'USD':
        return '\$';
      case 'EUR':
        return '€';
      case 'GBP':
        return '£';
      case 'INR':
        return '₹';
      default:
        return '\$';
    }
  }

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
      'updatedAt': updatedAt?.toIso8601String(),
      'ownerUid': ownerUid,
      'householdVisible': householdVisible,
      'splitWith': splitWith,
      'priceHistory': priceHistory,
      'customDays': customDays,
      'cardId': cardId,
      'customCategoryId': customCategoryId,
      'archivedAt': archivedAt?.toIso8601String(),
      'paymentMethod': paymentMethod,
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
    bool? householdVisible,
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
      householdVisible: householdVisible ?? this.householdVisible,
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
    );
  }

  /// Days until trial ends (for free trials)
  int get daysUntilTrialEnds {
    if (!isFreeTrial || trialEndDate == null) return -1;
    final now = clock.now();
    final today = DateTime(now.year, now.month, now.day);
    final end = DateTime(trialEndDate!.year, trialEndDate!.month, trialEndDate!.day);
    return end.difference(today).inDays;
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
