![Monthglass: see what's left to pay this month](docs/banner.png)

# Monthglass

An offline subscription tracker for Android, with bill and free trial reminders. No ads, no in-app purchases, no bank login, and you don't need an account.

**[Get it on Google Play](https://play.google.com/store/apps/details?id=com.sumedh.recurly)** · [Privacy policy](https://www.sum3dh.me/monthglass/privacy/) · [Case study](https://www.sum3dh.me/work/monthglass/)

[![CI](https://github.com/shelkesumedh2001/monthglass/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/shelkesumedh2001/monthglass/actions/workflows/ci.yml)
![Version 1.1.0](https://img.shields.io/badge/version-1.1.0-blue)
![License GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue)

> Monthglass was called Recurly until version 1.1.0. The package name is still `com.sumedh.recurly`, so existing installs update as usual.

| Home | Spending | Calendar | Split | Widget |
|---|---|---|---|---|
| <img src="docs/screenshots/home.webp" alt="Home screen with upcoming renewals" width="150"> | <img src="docs/screenshots/spending.webp" alt="Spending by category" width="150"> | <img src="docs/screenshots/calendar.webp" alt="Renewal calendar" width="150"> | <img src="docs/screenshots/split.webp" alt="Splitting a subscription" width="150"> | <img src="docs/screenshots/widget.webp" alt="Home screen widget" width="150"> |

## Features

**Subscriptions**
- Weekly, monthly, yearly and custom billing cycles
- Free trials with an end date and the price that follows
- Notes, a payment method and a category for each subscription
- Archive, and a 30-day window to restore deleted subscriptions

**Reminders and widgets**
- Renewal reminders 7, 3 or 1 day before, or on the day, at a time you choose
- Separate free trial reminders
- Three home screen widgets: what's left to pay this month, your next bills, and the whole month

**Spending**
- Totals by month, year and category
- A monthly budget
- Price history, and a simulator that shows what you'd save by cancelling
- A calendar of past and coming renewals
- 20 currencies, converted into yours
- Statement and payment due dates for credit cards

**Sharing and sync (optional, with an account)**
- Sync between your devices
- A household of up to 6 people
- Split a subscription equally or by percentage

**Your data**
- Works offline and stores your subscriptions on your phone
- Backup and restore, plus CSV and PDF export
- 9 themes, or one that follows your phone, and two app icons

The Android app uses Google Analytics for Firebase to count installs. The [privacy policy](https://www.sum3dh.me/monthglass/privacy/) has the details.

## Built with

| | |
|---|---|
| App | Flutter 3.41.2, Dart 3.11, Material 3 |
| State | Riverpod |
| Local storage | Hive |
| Accounts and sync | Firebase Auth, Cloud Firestore |
| Charts | fl_chart |
| Exchange rates | [Frankfurter](https://frankfurter.dev) |

Hive is the source of truth. Firestore mirrors it only when someone signs in, and changes made offline are sent later.

## Run it yourself

You need Flutter 3.41.2 and your own Firebase project, because `google-services.json` isn't in this repository. [SETUP_GUIDE.md](SETUP_GUIDE.md) explains how to set it up.

```bash
flutter pub get
dart run build_runner build --delete-conflicting-outputs
flutter run
```

Run the checks:

```bash
flutter analyze
flutter test
```

## Project structure

```
lib/
├── models/      Hive data models
├── providers/   Riverpod state
├── screens/     Full-page screens
├── services/    Storage, sync, reminders, currencies, export
├── theme/       Theme presets and design tokens
├── utils/       Billing dates, changelog and helpers
└── widgets/     Shared components and charts
```

## Contributing

Bug reports and pull requests are welcome. For a larger change, please open an issue first.

## License

[GPL-3.0](LICENSE). You can use, study, change and share the code. If you distribute a changed version, it has to stay under the same license.

Copyright (c) 2026 Sumedh Shelke
