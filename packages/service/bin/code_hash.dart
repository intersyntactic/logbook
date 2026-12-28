/// Prints the define a compiled build needs to name its code, from the
/// is_logbook_service source it is about to compile:
///
///     dart compile exe $(dart run is_logbook_service:code_hash) bin/main.dart
library;

import 'dart:io';

import 'package:is_logbook_service/is_logbook_service.dart';

void main() {
  final hash = LogbookService.measuredCode();
  if (hash == null) {
    stderr.writeln(
      'is_logbook_service cannot hash its code here (see '
      'AppendOnlyRecord.measuredCode), so a build cannot name its code.',
    );
    exitCode = 1;
    return;
  }
  stdout.writeln('-D${LogbookService.builtDefine}=${hash.hex}');
}
