import 'package:flutter/foundation.dart';

/// Lightweight cross-tab invalidation signal for Admin Dashboard metrics.
///
/// Bumped whenever an admin mutates staff memberships, pre-approved invites,
/// CSV imports, departments, project groups, or notices so returning to (or
/// viewing) the Dashboard immediately refreshes firm-scoped `count()` metrics.
class AdminMetricsInvalidator {
  AdminMetricsInvalidator._();

  static final ValueNotifier<int> revision = ValueNotifier<int>(0);

  static void bump() {
    revision.value = revision.value + 1;
  }
}
