import 'dart:async';

import 'package:firebase_core/firebase_core.dart';

/// Whether [error] means that the server couldn't be reached.
bool isConnectionError(Object error) =>
    error is TimeoutException ||
    error is FirebaseException &&
        (error.code == 'unavailable' || error.code == 'network-request-failed');

/// What to tell the user when [error] stopped something they did.
String errorText(Object error) => switch (error) {
      _ when isConnectionError(error) =>
        "Couldn't reach the server. Check your connection and try again.",
      FirebaseException(:final message, :final code) =>
        "That didn't work: ${message ?? code}",
      _ => error.toString().replaceFirst('Exception: ', ''),
    };
