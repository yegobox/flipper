import 'dart:async';

import 'package:flipper_services/posthog_service.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Counts how delegation does, without anything about the sale or customer.
final delegationMeasureProvider =
    Provider<void Function(String event, Map<String, Object> properties)>(
      (ref) =>
          (event, properties) => unawaited(
            PosthogService.instance.capture(event, properties: properties),
          ),
    );
