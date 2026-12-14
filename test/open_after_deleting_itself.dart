/// Deletes its own script, then opens a logbook, for the tests that a run
/// whose script cannot be read does not open, and that one which opened
/// before its script went still does. Arguments: the logbook's directory,
/// then `opened-first` to open and close a logbook before deleting. Prints
/// the code hash the last logbook opened with, or `null` when it would not
/// open.
library;

import 'dart:io';

import 'package:is_logbook/is_logbook.dart';

void main(List<String> args) {
  if (args.length > 1 && args[1] == 'opened-first') {
    Logbook.open(Directory(args[0]))!.close();
  }
  File.fromUri(Platform.script).deleteSync();
  final logbook = Logbook.open(Directory(args[0]));
  stdout.writeln(logbook?.codeHash.hex ?? 'null');
  logbook?.close();
}
