import 'package:flutter/widgets.dart';

/// For pages with something typed in that would be lost if they closed, so
/// that a tapped reminder leaves them open.
mixin UnsavedInput<T extends StatefulWidget> on State<T> {
  static final Map<Route<Object?>, UnsavedInput> _pages = {};

  /// Whether [route] shows a page with unsaved input.
  static bool isOn(Route<Object?> route) =>
      _pages[route]?.hasUnsavedInput ?? false;

  bool get hasUnsavedInput;

  Route<Object?>? _route;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route == null || route == _route) return;
    _pages.remove(_route);
    _pages[_route = route] = this;
  }

  @override
  void dispose() {
    _pages.remove(_route);
    super.dispose();
  }
}
