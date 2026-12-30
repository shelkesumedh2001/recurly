import '../utils/money.dart';
import 'exchange_rate.dart';

/// Split proposal model for subscription splitting
class SplitProposal {
  SplitProposal({
    required this.subId,
    required this.ownerUid,
    required this.partnerUid,
    required this.subscriptionName,
    required this.totalPrice,
    required this.partnerSharePercent,
    this.currency = 'USD',
    this.accepted = false,
    required this.createdAt,
    this.afterTrial = false,
  });

  factory SplitProposal.fromJson(Map<String, dynamic> json) {
    return SplitProposal(
      subId: json['subId'] as String,
      ownerUid: json['ownerUid'] as String,
      partnerUid: json['partnerUid'] as String,
      subscriptionName: json['subscriptionName'] as String? ?? '',
      totalPrice: (json['totalPrice'] as num?)?.toDouble() ?? 0,
      partnerSharePercent: (json['partnerSharePercent'] as num?)?.toDouble() ?? 50,
      currency: json['currency'] as String? ?? 'USD',
      accepted: json['accepted'] as bool? ?? false,
      createdAt: json['createdAt'] != null
          ? DateTime.parse(json['createdAt'] as String)
          : DateTime.now(),
      afterTrial: json['afterTrial'] as bool? ?? false,
    );
  }

  final String subId;
  final String ownerUid;
  final String partnerUid;
  final String subscriptionName;
  final double totalPrice;
  final double partnerSharePercent;
  final String currency;
  final bool accepted;
  final DateTime createdAt;

  /// The sub is still in its free trial: [totalPrice] is what it will
  /// charge once the trial ends, not what it charges now.
  final bool afterTrial;

  double get partnerShareAmount => totalPrice * (partnerSharePercent / 100);
  double get ownerShareAmount => totalPrice * (1 - partnerSharePercent / 100);

  /// Whether accepting [other] costs the member the same as this one.
  bool sameTermsAs(SplitProposal other) =>
      currency == other.currency &&
      afterTrial == other.afterTrial &&
      (totalPrice - other.totalPrice).abs() < 0.005 &&
      (partnerSharePercent - other.partnerSharePercent).abs() < 1e-9;

  /// [amount] in this proposal's currency.
  String formatAmount(double amount) => formatMoney(
        amount,
        CurrencyInfo.getSymbol(currency),
        currencyCode: currency,
      );

  Map<String, dynamic> toJson() {
    return {
      'subId': subId,
      'ownerUid': ownerUid,
      'partnerUid': partnerUid,
      'subscriptionName': subscriptionName,
      'totalPrice': totalPrice,
      'partnerSharePercent': partnerSharePercent,
      'currency': currency,
      'accepted': accepted,
      'createdAt': createdAt.toIso8601String(),
      'afterTrial': afterTrial,
    };
  }

  SplitProposal copyWith({
    String? subId,
    String? ownerUid,
    String? partnerUid,
    String? subscriptionName,
    double? totalPrice,
    double? partnerSharePercent,
    String? currency,
    bool? accepted,
    DateTime? createdAt,
    bool? afterTrial,
  }) {
    return SplitProposal(
      subId: subId ?? this.subId,
      ownerUid: ownerUid ?? this.ownerUid,
      partnerUid: partnerUid ?? this.partnerUid,
      subscriptionName: subscriptionName ?? this.subscriptionName,
      totalPrice: totalPrice ?? this.totalPrice,
      partnerSharePercent: partnerSharePercent ?? this.partnerSharePercent,
      currency: currency ?? this.currency,
      accepted: accepted ?? this.accepted,
      createdAt: createdAt ?? this.createdAt,
      afterTrial: afterTrial ?? this.afterTrial,
    );
  }
}
