/// Deletes its own script, then opens a logbook, for the test that a run
/// whose script cannot be read does not open. Argument: the logbook's
/// directory. Prints the code hash the logbook opened with, or `null` when
/// it would not open.
library;

import 'dart:io';

import 'package:is_logbook/is_logbook.dart';

void main(List<String> args) {
  File.fromUri(Platform.script).deleteSync();
  final logbook = Logbook.open(Directory(args[0]));
  stdout.writeln(logbook?.codeHash.hex ?? 'null');
  logbook?.close();
}
