import 'dart:io';
import 'dart:ui' as ui;

import 'package:clock/clock.dart';
import 'package:csv/csv.dart';
import 'package:flutter/foundation.dart';
import 'package:intl/intl.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import '../models/custom_category.dart';
import '../models/enums.dart';
import '../models/exchange_rate.dart';
import '../models/subscription.dart';
import '../utils/billing_cycle.dart';
import '../utils/money.dart';
import '../utils/money_sum.dart';
import '../utils/payment_methods.dart';
import '../utils/price_change.dart';
import 'credit_card_service.dart';
import 'currency_service.dart';

/// Service for exporting subscription data to various formats
class ExportService {
  // Singleton pattern
  factory ExportService() => _instance;
  ExportService._internal();
  static final ExportService _instance = ExportService._internal();

  /// Get ASCII-safe currency symbol for PDF (fallback for fonts without Unicode support)
  String _getPdfSafeSymbol(String currencyCode) {
    switch (currencyCode) {
      case 'USD':
      case 'CAD':
      case 'AUD':
      case 'SGD':
      case 'HKD':
      case 'MXN':
        return '\$';
      case 'EUR':
        return 'EUR ';
      case 'GBP':
        return 'GBP ';
      case 'INR':
        return 'INR ';
      case 'JPY':
        return 'JPY ';
      case 'CNY':
        return 'CNY ';
      case 'KRW':
        return 'KRW ';
      case 'CHF':
        return 'CHF ';
      case 'BRL':
        return 'R\$';
      case 'SEK':
      case 'NOK':
      case 'DKK':
        return 'kr ';
      case 'PLN':
        return 'PLN ';
      case 'THB':
        return 'THB ';
      case 'MYR':
        return 'RM ';
      default:
        return '$currencyCode ';
    }
  }

  /// Format amount for PDF with safe symbols
  String _formatPdfAmount(double amount, String currencyCode) {
    final symbol = _getPdfSafeSymbol(currencyCode);
    if (currencyCode == 'JPY' || currencyCode == 'KRW') {
      return '$symbol${amount.round()}';
    }
    return formatMoney(amount, symbol);
  }

  /// Export subscriptions to CSV and share
  Future<void> exportToCsv(
    List<Subscription> subscriptions, {
    required String displayCurrency,
    required CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    double Function(Subscription sub)? shareOf,
    String Function(Subscription sub)? categoryName,
  }) async {
    try {
      final csvData = csvRows(
        subscriptions,
        displayCurrency: displayCurrency,
        currencyService: currencyService,
        exchangeRates: exchangeRates,
        shareOf: shareOf,
        categoryName: categoryName,
      );
      final csv = const ListToCsvConverter().convert(csvData);

      final directory = await getTemporaryDirectory();
      final fileName = 'monthglass_subscriptions_${DateFormat('yyyyMMdd').format(DateTime.now())}.csv';
      final file = File('${directory.path}/$fileName');
      await file.writeAsString(csv);

      // Share without text parameter to avoid the text file issue
      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'text/csv')],
        subject: 'Monthglass Subscriptions',
      );

      debugPrint('CSV exported: ${file.path}');
    } catch (e) {
      debugPrint('Failed to export CSV: $e');
      rethrow;
    }
  }

  /// Export subscriptions to PDF and share
  Future<void> exportToPdf(
    List<Subscription> subscriptions, {
    required double totalMonthlySpend,
    required Map<UnifiedCategory, double> categorySpend,
    required String displayCurrency,
    required CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    double Function(Subscription sub)? shareOf,
    String Function(Subscription sub)? categoryName,
  }) async {
    try {
      final nameOf = categoryName ?? (Subscription s) => s.category.displayName;
      final drawn = await drawUnsupported(
        names: subscriptions.map((s) => s.name),
        categories: [
          ...subscriptions.map(nameOf),
          ...categorySpend.keys.map((c) => c.name),
        ],
      );
      final pdf = buildPdfReport(
        subscriptions,
        drawn: drawn,
        totalMonthlySpend: totalMonthlySpend,
        categorySpend: categorySpend,
        displayCurrency: displayCurrency,
        currencyService: currencyService,
        exchangeRates: exchangeRates,
        shareOf: shareOf,
        categoryName: categoryName,
      );

      final directory = await getTemporaryDirectory();
      final fileName = 'monthglass_report_${DateFormat('yyyyMMdd').format(DateTime.now())}.pdf';
      final file = File('${directory.path}/$fileName');
      await file.writeAsBytes(await pdf.save());

      await Share.shareXFiles(
        [XFile(file.path, mimeType: 'application/pdf')],
        subject: 'Monthglass Subscription Report',
      );

      debugPrint('PDF exported: ${file.path}');
    } catch (e) {
      debugPrint('Failed to export PDF: $e');
      rethrow;
    }
  }

  /// Room for a name and for a category in the narrowest of the tables.
  static const double _nameWidth = 130;
  static const double _categoryWidth = 90;

  /// Pictures of the texts the fonts of a PDF have no letters for, such as
  /// names in Japanese or Hindi or with an emoji, drawn with the phone's own
  /// fonts. Embedding fonts for every script would make the app far bigger.
  @visibleForTesting
  Future<DrawnTexts> drawUnsupported({
    required Iterable<String> names,
    required Iterable<String> categories,
  }) async =>
      {
        for (final (texts, width) in [
          (names.toSet(), _nameWidth),
          (categories.toSet(), _categoryWidth),
        ])
          for (final text in texts)
            if (text.runes.any((rune) => rune > 0xff))
              (text, width): await _draw(text, width),
      };

  Future<pw.Widget> _draw(String text, double width) async {
    // Pixels per point, sharp enough for print.
    const scale = 4.0;
    final builder = ui.ParagraphBuilder(
      ui.ParagraphStyle(
        textAlign: ui.TextAlign.left,
        textDirection: Bidi.detectRtlDirectionality(text)
            ? ui.TextDirection.rtl
            : ui.TextDirection.ltr,
        maxLines: 4,
        ellipsis: '…',
      ),
    )
      ..pushStyle(
        ui.TextStyle(color: const ui.Color(0xFF000000), fontSize: 9 * scale),
      )
      ..addText(text);
    final paragraph = builder.build()
      ..layout(ui.ParagraphConstraints(width: width * scale));
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawParagraph(paragraph, ui.Offset.zero);
    final picture = recorder.endRecording();
    final w = paragraph.longestLine.ceil().clamp(1, (width * scale).ceil());
    final h = paragraph.height.ceil().clamp(1, 1000);
    final image = await picture.toImage(w, h);
    try {
      final pixels = await image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      return pw.Image(
        pw.RawImage(
          bytes: pixels!.buffer.asUint8List(),
          width: w,
          height: h,
        ),
        width: w / scale,
        height: h / scale,
      );
    } finally {
      image.dispose();
      picture.dispose();
      paragraph.dispose();
    }
  }

  /// The report itself, as many pages as it takes.
  @visibleForTesting
  pw.Document buildPdfReport(
    List<Subscription> subscriptions, {
    required double totalMonthlySpend,
    required Map<UnifiedCategory, double> categorySpend,
    required String displayCurrency,
    required CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    double Function(Subscription sub)? shareOf,
    String Function(Subscription sub)? categoryName,
    DrawnTexts drawn = const {},
  }) {
    final pdf = pw.Document();

    // Sort subscriptions by monthly equivalent (highest first)
    // Compared in the display currency (raw numbers mix currencies).
    double cost(Subscription s) => currencyService.convert(
          amount: s.monthlyEquivalent,
          from: s.currency,
          to: displayCurrency,
          rates: exchangeRates,
        );
    final sortedSubs = List<Subscription>.from(subscriptions)
      ..sort((a, b) => cost(b).compareTo(cost(a)));

    final monthly = MoneySum();
    for (final sub in subscriptions) {
      monthly.add(
        currencyService.convertOrKeep(
          amount: sub.monthlyEquivalent * (shareOf?.call(sub) ?? 1),
          from: sub.currency,
          to: displayCurrency,
          rates: exchangeRates,
        ),
      );
    }
    // Without an exchange rate there is no total to divide up or compare.
    final converted =
        monthly.amounts.keys.every((currency) => currency == displayCurrency);

    // Calculate additional analytics
    final upcomingRenewals = _getUpcomingRenewals(subscriptions, 30);
    final billingBreakdown = _getBillingCycleBreakdown(
      subscriptions, displayCurrency, currencyService, exchangeRates,
      shareOf: shareOf,
    );
    final avgCost = subscriptions.isEmpty
        ? 0.0
        : totalMonthlySpend / subscriptions.length;

    pdf.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.all(40),
        build: (context) => [
          // Header
          _buildPdfHeader(
            converted
                ? _formatPdfAmount(totalMonthlySpend, displayCurrency)
                : monthly.format(formatWithCode, currency: displayCurrency),
            subscriptions.length,
          ),
          pw.SizedBox(height: 24),
          if (!converted) ...[
            pw.Text(
              'Some prices could not be converted to $displayCurrency because '
              'their exchange rates were not available. They are shown in '
              'their own currency.',
              style: const pw.TextStyle(fontSize: 10),
            ),
            pw.SizedBox(height: 24),
          ],

          // Key metrics
          if (converted) ...[
            _buildPdfKeyMetrics(totalMonthlySpend, subscriptions.length, avgCost, displayCurrency),
            pw.SizedBox(height: 24),
          ],

          // Upcoming renewals (next 30 days)
          if (upcomingRenewals.isNotEmpty) ...[
            _buildPdfUpcomingRenewals(upcomingRenewals, displayCurrency, currencyService, exchangeRates, drawn),
            pw.SizedBox(height: 24),
          ],

          // Billing cycle breakdown
          _buildPdfBillingBreakdown(billingBreakdown, displayCurrency),
          pw.SizedBox(height: 24),

          // Price changes section (only if any exist)
          ..._buildPdfPriceChanges(
            subscriptions,
            currencyService,
            exchangeRates,
            drawn,
          ),

          // Category breakdown
          if (converted) ...[
            _buildPdfCategoryBreakdown(categorySpend, totalMonthlySpend, displayCurrency, drawn),
            pw.SizedBox(height: 24),
          ],

          // All subscriptions table
          ..._buildPdfSubscriptionsTable(
            sortedSubs, displayCurrency, currencyService, exchangeRates, drawn,
            categoryName: categoryName,
          ),
        ],
        footer: (context) => pw.Container(
          alignment: pw.Alignment.centerRight,
          margin: const pw.EdgeInsets.only(top: 20),
          child: pw.Text(
            'Generated by Monthglass · ${DateFormat.yMMMd().format(DateTime.now())}',
            style: const pw.TextStyle(
              fontSize: 10,
              color: PdfColors.grey600,
            ),
          ),
        ),
      ),
    );

    return pdf;
  }

  /// Every renewal in the next [days] days, with the days until it
  List<MapEntry<Subscription, int>> _getUpcomingRenewals(
    List<Subscription> subscriptions,
    int days,
  ) {
    final now = clock.now();
    final end = DateTime(now.year, now.month, now.day + days);
    return [
      for (final sub in subscriptions)
        for (final bill in sub.upcomingRenewals(end))
          MapEntry(sub, calendarDaysBetween(now, bill)),
    ]..sort((a, b) => a.value.compareTo(b.value));
  }

  /// Get breakdown by billing cycle
  Map<BillingCycle, _BillingStats> _getBillingCycleBreakdown(
    List<Subscription> subscriptions,
    String displayCurrency,
    CurrencyService currencyService,
    ExchangeRateCache? exchangeRates, {
    double Function(Subscription sub)? shareOf,
  }) {
    final breakdown = <BillingCycle, _BillingStats>{};

    for (final sub in subscriptions) {
      // What I pay, in the display currency
      final monthly = currencyService.convertOrKeep(
        amount: sub.monthlyEquivalent * (shareOf?.call(sub) ?? 1),
        from: sub.currency,
        to: displayCurrency,
        rates: exchangeRates,
      );

      breakdown.putIfAbsent(sub.billingCycle, _BillingStats.new)
        ..count += 1
        ..totalMonthly.add(monthly);
    }

    return breakdown;
  }

  /// Generate CSV data rows
  @visibleForTesting
  List<List<dynamic>> csvRows(
    List<Subscription> subscriptions, {
    required String displayCurrency,
    required CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    double Function(Subscription sub)? shareOf,
    String Function(Subscription sub)? categoryName,
  }) {
    final nameOf = categoryName ?? (Subscription s) => s.category.displayName;
    final List<List<dynamic>> rows = [];
    final symbol = CurrencyInfo.getSymbol(displayCurrency);
    String inTotal(double amount, String currency) =>
        currency == displayCurrency
            ? formatMoney(amount, symbol)
            : formatWithCode(amount, currency);

    // Header row
    rows.add([
      'Name',
      'Price',
      'Currency',
      'Billing Cycle',
      // My share for split subs — the same figure as the app's totals.
      'Your Monthly Cost ($displayCurrency)',
      'Category',
      'Next Renewal',
      'Days Until Renewal',
      // `firstBillDate` is the billing anchor: the true first bill for
      // legacy data, but the last bill before tracking began for subs
      // added via the next-bill form — "first known" is the accurate common
      // label, "First Bill Date" was not.
      'First Known Bill',
      'Paid With',
      'Notes',
      'Price History',
    ]);

    final totalMonthly = MoneySum();

    // Data rows
    for (final sub in subscriptions) {
      final monthly = currencyService.convertOrKeep(
        amount: sub.monthlyEquivalent * (shareOf?.call(sub) ?? 1),
        from: sub.currency,
        to: displayCurrency,
        rates: exchangeRates,
      );
      totalMonthly.add(monthly);

      // Format price history as "100@2025-01-15; 150@2025-06-01"
      String priceHistoryStr = '';
      if (sub.priceHistory != null && sub.priceHistory!.isNotEmpty) {
        priceHistoryStr = sub.priceHistory!.map((entry) {
          final price = roundCents((entry['price'] as num).toDouble()).toStringAsFixed(2);
          final date = DateTime.parse(entry['date'] as String);
          final currency = entry['currency'] as String?;
          final unit =
              currency == null || currency == sub.currency ? '' : ' $currency';
          return '$price$unit@${DateFormat('yyyy-MM-dd').format(date)}';
        }).join('; ');
      }

      rows.add([
        sub.name,
        roundCents(sub.currentPrice).toStringAsFixed(2),
        sub.currency,
        sub.billingCycle.displayName,
        // Without an exchange rate, with its currency: not to be added up.
        if (monthly.currency == displayCurrency)
          roundCents(monthly.amount).toStringAsFixed(2)
        else
          formatWithCode(monthly.amount, monthly.currency),
        nameOf(sub),
        DateFormat('yyyy-MM-dd').format(sub.nextBillDate),
        sub.daysUntilRenewal,
        DateFormat('yyyy-MM-dd').format(sub.firstBillDate),
        paidWithLabel(
              sub,
              card: CreditCardService().getCardById(sub.cardId),
            ) ??
            '',
        sub.notes ?? '',
        priceHistoryStr,
      ]);
    }

    // Empty row before summary
    rows
      ..add([])
      ..add(['--- SUMMARY ---'])
      ..add([
        'Total Subscriptions',
        subscriptions.length,
      ])
      ..add([
        'Total Monthly Spend',
        // Same rounding as Analytics: round the monthly total, then x12,
        // so the yearly figure matches the app to the cent.
        totalMonthly.format(inTotal, currency: displayCurrency),
      ])
      ..add([
        'Total Yearly Spend',
        totalMonthly.format(
          (amount, currency) => inTotal(roundMoney(amount * 12), currency),
          currency: displayCurrency,
        ),
    ]);

    return rows;
  }

  /// Build PDF header
  pw.Widget _buildPdfHeader(String monthlySpend, int count) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(20),
      decoration: pw.BoxDecoration(
        color: PdfColor.fromHex('#2B2625'),
        borderRadius: pw.BorderRadius.circular(12),
      ),
      child: pw.Row(
        mainAxisAlignment: pw.MainAxisAlignment.spaceBetween,
        children: [
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.start,
            children: [
              pw.Text(
                'Subscription Report',
                style: pw.TextStyle(
                  fontSize: 24,
                  fontWeight: pw.FontWeight.bold,
                  color: PdfColors.white,
                ),
              ),
              pw.SizedBox(height: 4),
              pw.Text(
                '$count active subscription${count == 1 ? '' : 's'}',
                style: pw.TextStyle(
                  fontSize: 12,
                  color: PdfColor.fromHex('#9A9A9A'),
                ),
              ),
            ],
          ),
          pw.Column(
            crossAxisAlignment: pw.CrossAxisAlignment.end,
            children: [
              // Amounts in several currencies can be long.
              pw.ConstrainedBox(
                constraints: const pw.BoxConstraints(maxWidth: 225),
                child: pw.FittedBox(
                  fit: pw.BoxFit.scaleDown,
                  child: pw.Text(
                    monthlySpend,
                    style: pw.TextStyle(
                      fontSize: 28,
                      fontWeight: pw.FontWeight.bold,
                      color: PdfColor.fromHex('#E74C3C'),
                    ),
                  ),
                ),
              ),
              pw.Text(
                'per month',
                style: pw.TextStyle(
                  fontSize: 11,
                  color: PdfColor.fromHex('#9A9A9A'),
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  /// Build key metrics section
  pw.Widget _buildPdfKeyMetrics(double monthly, int count, double avgCost, String displayCurrency) {
    final yearly = monthly * 12;
    final daily = monthly / 30;

    return pw.Row(
      mainAxisAlignment: pw.MainAxisAlignment.spaceAround,
      children: [
        _buildMetricBox('Yearly Cost', _formatPdfAmount(yearly, displayCurrency), PdfColor.fromHex('#48A868')),
        _buildMetricBox('Daily Cost', _formatPdfAmount(daily, displayCurrency), PdfColor.fromHex('#F4A089')),
        _buildMetricBox('Avg per Sub', _formatPdfAmount(avgCost, displayCurrency), PdfColor.fromHex('#9B59B6')),
      ],
    );
  }

  pw.Widget _buildMetricBox(String label, String value, PdfColor color) {
    return pw.Container(
      width: 140,
      padding: const pw.EdgeInsets.all(14),
      decoration: pw.BoxDecoration(
        border: pw.Border.all(color: PdfColors.grey300),
        borderRadius: pw.BorderRadius.circular(8),
      ),
      child: pw.Column(
        children: [
          // The same height in every box, however small the amount gets.
          pw.SizedBox(
            height: 22,
            child: pw.FittedBox(
              fit: pw.BoxFit.scaleDown,
              child: pw.Text(
                value,
                style: pw.TextStyle(
                  fontSize: 18,
                  fontWeight: pw.FontWeight.bold,
                  color: color,
                ),
              ),
            ),
          ),
          pw.SizedBox(height: 4),
          pw.Text(
            label,
            style: const pw.TextStyle(
              fontSize: 10,
              color: PdfColors.grey600,
            ),
          ),
        ],
      ),
    );
  }

  /// Build upcoming renewals section
  pw.Widget _buildPdfUpcomingRenewals(
    List<MapEntry<Subscription, int>> renewals,
    String displayCurrency,
    CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    DrawnTexts drawn,
  ) {
    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          children: [
            pw.Container(
              width: 4,
              height: 16,
              color: PdfColor.fromHex('#E74C3C'),
            ),
            pw.SizedBox(width: 8),
            pw.Text(
              'Upcoming Renewals (Next 30 Days)',
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 12),
        pw.Table(
          border: pw.TableBorder.all(color: PdfColors.grey300),
          columnWidths: {
            0: const pw.FlexColumnWidth(3),
            1: const pw.FlexColumnWidth(2),
            2: const pw.FlexColumnWidth(2),
          },
          children: [
            pw.TableRow(
              decoration: const pw.BoxDecoration(color: PdfColors.grey100),
              children: [
                _buildTableCell('Subscription', isHeader: true),
                _buildTableCell('Amount', isHeader: true),
                _buildTableCell('Renews In', isHeader: true),
              ],
            ),
            ...renewals.take(10).map((entry) {
              final sub = entry.key;
              final days = entry.value;
              final daysText = days == 0 ? 'Today' : days == 1 ? 'Tomorrow' : '$days days';

              // Convert to display currency
              final price = currencyService.convertOrKeep(
                amount: sub.chargePerRenewal,
                from: sub.currency,
                to: displayCurrency,
                rates: exchangeRates,
              );

              return pw.TableRow(
                children: [
                  _buildTableCell(sub.name, drawn: drawn[(sub.name, _nameWidth)]),
                  _buildTableCell(
                    price.currency == displayCurrency
                        ? _formatPdfAmount(price.amount, displayCurrency)
                        : formatWithCode(price.amount, price.currency),
                  ),
                  _buildTableCell(daysText),
                ],
              );
            }),
          ],
        ),
        if (renewals.length > 10)
          pw.Padding(
            padding: const pw.EdgeInsets.only(top: 4),
            child: pw.Text(
              '+ ${renewals.length - 10} more',
              style: const pw.TextStyle(fontSize: 9, color: PdfColors.grey600),
            ),
          ),
      ],
    );
  }

  /// Build billing cycle breakdown
  pw.Widget _buildPdfBillingBreakdown(Map<BillingCycle, _BillingStats> breakdown, String displayCurrency) {
    if (breakdown.isEmpty) return pw.SizedBox();

    final sortedEntries = breakdown.entries.toList()
      ..sort((a, b) => b.value.count.compareTo(a.value.count));

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          children: [
            pw.Container(
              width: 4,
              height: 16,
              color: PdfColor.fromHex('#9B59B6'),
            ),
            pw.SizedBox(width: 8),
            pw.Text(
              'By Billing Cycle',
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 12),
        pw.Wrap(
          runSpacing: 8,
          children: sortedEntries.map((entry) {
            return pw.Container(
              margin: const pw.EdgeInsets.only(right: 16),
              padding: const pw.EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              decoration: pw.BoxDecoration(
                color: PdfColors.grey100,
                borderRadius: pw.BorderRadius.circular(6),
              ),
              child: pw.Column(
                children: [
                  pw.Text(
                    '${entry.value.count}',
                    style: pw.TextStyle(
                      fontSize: 16,
                      fontWeight: pw.FontWeight.bold,
                    ),
                  ),
                  pw.Text(
                    entry.key.displayName,
                    style: const pw.TextStyle(fontSize: 10),
                  ),
                  pw.Text(
                    '${entry.value.totalMonthly.format(
                      (amount, currency) => currency == displayCurrency
                          ? _formatPdfAmount(amount, currency)
                          : formatWithCode(amount, currency),
                      currency: displayCurrency,
                    )}/mo',
                    style: const pw.TextStyle(
                      fontSize: 9,
                      color: PdfColors.grey600,
                    ),
                  ),
                ],
              ),
            );
          }).toList(),
        ),
      ],
    );
  }

  /// Build PDF category breakdown
  pw.Widget _buildPdfCategoryBreakdown(
    Map<UnifiedCategory, double> categorySpend,
    double total,
    String displayCurrency,
    DrawnTexts drawn,
  ) {
    // Nothing to divide up with only free trials.
    if (categorySpend.isEmpty || total <= 0) return pw.SizedBox();

    final sortedCategories = categorySpend.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));

    return pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.start,
      children: [
        pw.Row(
          children: [
            pw.Container(
              width: 4,
              height: 16,
              color: PdfColor.fromHex('#00BCD4'),
            ),
            pw.SizedBox(width: 8),
            pw.Text(
              'By Category',
              style: pw.TextStyle(
                fontSize: 14,
                fontWeight: pw.FontWeight.bold,
              ),
            ),
          ],
        ),
        pw.SizedBox(height: 12),
        ...sortedCategories.map((entry) {
          final percentage = entry.value / total * 100;
          return pw.Container(
            margin: const pw.EdgeInsets.only(bottom: 8),
            child: pw.Row(
              children: [
                pw.SizedBox(
                  width: 100,
                  // Aligned, a picture takes all of the width as well.
                  child: pw.Align(
                    alignment: pw.Alignment.centerLeft,
                    child: drawn[(entry.key.name, _categoryWidth)] ??
                        pw.Text(
                          entry.key.name,
                          maxLines: 4,
                          style: const pw.TextStyle(fontSize: 11),
                        ),
                  ),
                ),
                pw.SizedBox(width: 8),
                pw.Expanded(
                  child: pw.LayoutBuilder(
                    builder: (context, constraints) => pw.Stack(
                      children: [
                        pw.Container(
                          height: 14,
                          decoration: pw.BoxDecoration(
                            color: PdfColors.grey200,
                            borderRadius: pw.BorderRadius.circular(4),
                          ),
                        ),
                        pw.Container(
                          height: 14,
                          width: constraints!.maxWidth * (entry.value / total),
                          decoration: pw.BoxDecoration(
                            color: PdfColor.fromHex('#E74C3C'),
                            borderRadius: pw.BorderRadius.circular(4),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                pw.SizedBox(width: 8),
                pw.SizedBox(
                  width: 110,
                  child: pw.Text(
                    '${_formatPdfAmount(entry.value, displayCurrency)} (${percentage.toStringAsFixed(0)}%)',
                    style: const pw.TextStyle(fontSize: 10),
                    textAlign: pw.TextAlign.right,
                  ),
                ),
              ],
            ),
          );
        }),
      ],
    );
  }

  /// Starts a new page unless the title of a table and its first rows still
  /// fit on this one.
  pw.Widget _tableStart() => pw.NewPage(freeSpace: 100);

  /// Build PDF subscriptions table
  ///
  /// Long tables stand on their own on the page: only there can they go on
  /// over the next pages. Inside a column they would have to fit on one.
  List<pw.Widget> _buildPdfSubscriptionsTable(
    List<Subscription> subscriptions,
    String displayCurrency,
    CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    DrawnTexts drawn, {
    String Function(Subscription sub)? categoryName,
  }) {
    final categoryOf =
        categoryName ?? (Subscription s) => s.category.displayName;
    return [
      _tableStart(),
      pw.Row(
        children: [
          pw.Container(
            width: 4,
            height: 16,
            color: PdfColor.fromHex('#F4A089'),
          ),
          pw.SizedBox(width: 8),
          pw.Text(
            'All Subscriptions',
            style: pw.TextStyle(
              fontSize: 14,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ],
      ),
      pw.SizedBox(height: 12),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300),
        columnWidths: {
          0: const pw.FlexColumnWidth(3),
          1: const pw.FlexColumnWidth(1.5),
          2: const pw.FlexColumnWidth(1.5),
          3: const pw.FlexColumnWidth(2),
          4: const pw.FlexColumnWidth(1.5),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: const pw.BoxDecoration(color: PdfColors.grey100),
            children: [
              _buildTableCell('Name', isHeader: true),
              _buildTableCell('Price', isHeader: true),
              _buildTableCell('Cycle', isHeader: true),
              _buildTableCell('Category', isHeader: true),
              _buildTableCell('Next Bill', isHeader: true),
            ],
          ),
          ...subscriptions.map((sub) {
            // Convert to display currency
            final price = currencyService.convertOrKeep(
              amount: sub.currentPrice,
              from: sub.currency,
              to: displayCurrency,
              rates: exchangeRates,
            );

            return pw.TableRow(
              children: [
                _buildTableCell(sub.name, drawn: drawn[(sub.name, _nameWidth)]),
                _buildTableCell(
                  price.currency == displayCurrency
                      ? _formatPdfAmount(price.amount, displayCurrency)
                      : formatWithCode(price.amount, price.currency),
                ),
                _buildTableCell(sub.billingCycle.displayName),
                _buildTableCell(
                  categoryOf(sub),
                  drawn: drawn[(categoryOf(sub), _categoryWidth)],
                ),
                _buildTableCell(DateFormat.MMMd().format(sub.nextBillDate)),
              ],
            );
          }),
        ],
      ),
    ];
  }

  /// Build PDF price changes section (returns empty list if no price changes exist)
  List<pw.Widget> _buildPdfPriceChanges(
    List<Subscription> subscriptions,
    CurrencyService currencyService,
    ExchangeRateCache? exchangeRates,
    DrawnTexts drawn,
  ) {
    final subsWithChanges = subscriptions.where((s) => s.hasPriceHistory).toList();
    if (subsWithChanges.isEmpty) return [];

    // Sort by most recent change
    subsWithChanges.sort((a, b) {
      final aDate = DateTime.parse(a.lastPriceChange!['date'] as String);
      final bDate = DateTime.parse(b.lastPriceChange!['date'] as String);
      return bDate.compareTo(aDate);
    });

    return [
      _tableStart(),
      pw.Row(
        children: [
          pw.Container(
            width: 4,
            height: 16,
            color: PdfColor.fromHex('#E67E22'),
          ),
          pw.SizedBox(width: 8),
          pw.Text(
            'Price Changes',
            style: pw.TextStyle(
              fontSize: 14,
              fontWeight: pw.FontWeight.bold,
            ),
          ),
        ],
      ),
      pw.SizedBox(height: 12),
      pw.Table(
        border: pw.TableBorder.all(color: PdfColors.grey300),
        columnWidths: {
          0: const pw.FlexColumnWidth(3),
          1: const pw.FlexColumnWidth(2),
          2: const pw.FlexColumnWidth(2),
          3: const pw.FlexColumnWidth(1.5),
          4: const pw.FlexColumnWidth(2),
        },
        children: [
          pw.TableRow(
            repeat: true,
            decoration: const pw.BoxDecoration(color: PdfColors.grey100),
            children: [
              _buildTableCell('Subscription', isHeader: true),
              _buildTableCell('Old Price', isHeader: true),
              _buildTableCell('New Price', isHeader: true),
              _buildTableCell('Change', isHeader: true),
              _buildTableCell('Date', isHeader: true),
            ],
          ),
          ...subsWithChanges.map((sub) {
            final oldPrice = (sub.lastPriceChange!['price'] as num).toDouble();
            final changeDate = DateTime.parse(sub.lastPriceChange!['date'] as String);
            final changePercent = lastPriceChangeOf(
              sub,
              currencyService: currencyService,
              rates: exchangeRates,
            )?.percent;

            return pw.TableRow(
              children: [
                _buildTableCell(sub.name, drawn: drawn[(sub.name, _nameWidth)]),
                _buildTableCell(
                  _formatPdfAmount(
                    oldPrice,
                    sub.lastPriceChange!['currency'] as String? ??
                        sub.currency,
                  ),
                ),
                _buildTableCell(
                  _formatPdfAmount(priceSinceLastChange(sub), sub.currency),
                ),
                _buildTableCell(
                  changePercent == null
                      ? '-'
                      : '${changePercent >= 0 ? '+' : ''}${changePercent.toStringAsFixed(1)}%',
                ),
                _buildTableCell(DateFormat.MMMd().format(changeDate)),
              ],
            );
          }),
        ],
      ),
      pw.SizedBox(height: 24),
    ];
  }

  // A row can't continue on the next page, so no text may fill a whole one.
  pw.Widget _buildTableCell(
    String text, {
    bool isHeader = false,
    pw.Widget? drawn,
  }) {
    return pw.Container(
      padding: const pw.EdgeInsets.all(8),
      alignment: drawn == null ? null : pw.Alignment.topLeft,
      child: drawn ?? pw.Text(
        text,
        maxLines: 8,
        style: pw.TextStyle(
          fontSize: isHeader ? 10 : 9,
          fontWeight: isHeader ? pw.FontWeight.bold : pw.FontWeight.normal,
        ),
      ),
    );
  }
}

/// Helper class for billing stats
class _BillingStats {
  int count = 0;
  final MoneySum totalMonthly = MoneySum();
}

/// Pictures of texts, by the text and the width they were made for.
typedef DrawnTexts = Map<(String, double), pw.Widget>;
