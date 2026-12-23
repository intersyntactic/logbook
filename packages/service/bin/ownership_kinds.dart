/// Prints the kinds that decide chain ownership in the is_logbook_service source it
/// runs from, one per line, so a deploy can refuse a sender table that names
/// another release's ownership kind:
///
///     dart run is_logbook_service:ownership_kinds
library;

import 'package:is_logbook_service/is_logbook_service.dart';

void main() {
  for (final ownership in OwnershipKind.values) {
    print(ownership.kind.name);
  }
}
