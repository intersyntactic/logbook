/// Opens a record as the service does and adds one entry, for the tests
/// that a compiled build names the service's code. Argument: the record's
/// directory. Prints the code hash it opened with, or `null` when it would
/// not open.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:is_logbook_service/is_logbook_service.dart';

void main(List<String> args) {
  final record = LogbookService.openRecord(Directory(args[0]));
  if (record == null) {
    stdout.writeln('null');
    return;
  }
  record.add(Uint8List.fromList('compiled'.codeUnits));
  stdout.writeln(record.codeHash.hex);
  record.close();
}
