/// Adds the bytes of a file to the logbook in a folder, past the service:
/// `add <logbook folder> <file>`. The tests run it while the service is
/// stopped, to plant an entry the service never checked.
library;

import 'dart:io';

import 'package:is_logbook/is_logbook.dart';

void main(List<String> args) {
  if (args case [final folder, final file]) {
    final logbook = Logbook.open(Directory(folder));
    if (logbook == null) {
      stderr.writeln('is_logbook cannot name its own code');
      exitCode = 1;
      return;
    }
    logbook
      ..add(File(file).readAsBytesSync())
      ..close();
    return;
  }
  stderr.writeln('usage: add <logbook folder> <file>');
  exitCode = 64;
}
